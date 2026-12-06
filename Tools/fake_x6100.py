#!/usr/bin/env python3
"""
Fake X6100: a stand-in for the network server of the 1KO125 firmware, to
develop and test the app without the radio.

It follows the behaviour of src/cat/lan/cat_lan.cpp (handshake, login,
token, conninfo/status, CI-V port, audio port) and answers the CI-V
commands the app uses (03/04/05/06, 1A 06, 27 10/11, 7E 01/02/03), sending transceive
notifications, a synthetic scope stream (475 bins, 0..200) like
scope_streamer.cpp, and receive audio (16-bit PCM, about 27 packets/s):
noise plus a tone for every station inside the passband, so tuning
changes its pitch as on the radio.

    python3 Tools/fake_x6100.py            # listens on 0.0.0.0:50001-50003
    python3 Tools/fake_x6100.py --old      # firmware before 1KO125 021ffd6:
                                           # drops 6-byte frames, no 7E 01/02/03
    then connect the app (or x6100-cli) to 127.0.0.1
"""

import math
import random
import signal
import socket
import sys
import struct
import threading
import time

CONTROL_PORT, CIV_PORT, AUDIO_PORT = 50001, 50002, 50003
RADIO = 0xA4
NBINS = 475
FULL_BW = 100_000
OLD_FIRMWARE = "--old" in sys.argv

lock = threading.RLock()
state = {
    "freq": 14_074_000,
    "mode": 0x01,        # CI-V mode
    "data": True,        # USB-D
    "scope_on": False,
    "scope_data": False,
    "func": {0x02: 0, 0x22: 0, 0x40: 0},     # PRE, NB, NR
    "level": {0x02: 100, 0x03: 0},           # RF gain, squelch, 0..100
    "key_tone": 700,
    "att": 0,
    "ptt": 0,           # 1 while transmitting
    "lan_ptt": False,   # PTT switched on over the LAN (watchdog armed)
    "last_tx_audio": 0.0,
    "tx_samples": 0,
    "tx_peak": 0,
    "zoom": 1,          # cfg.mode.zoom: 1, 2, 4, 8
    # DNF, global (settings_manager.h): on, auto, centre 100-3000, width 10-100
    "dnf": {"on": 0, "auto": 0, "center": 1000, "width": 50},
    # 7E 03 fields: callsign, locator, town, name (empty = not set)
    "station": ["N0CALL", "JN45", "Città di prova", "Niccolò"],
    # Filter parameters per mode group, like settings_manager.cpp
    # (filter_low / filter_high; in CW filter_high is the width).
    "filter": {"ssb": [50, 2950], "cw": [0, 500], "am": [0, 4000]},
}


def filter_group(mode):
    return {3: "cw", 7: "cw", 2: "am", 5: "am"}.get(mode, "ssb")


def filter_edges():
    """cur_filter_low_compute / cur_filter_high_compute"""
    g = filter_group(state["mode"])
    low, high = state["filter"][g]
    if g == "am":
        return 0, high
    if g == "cw":
        lo = max(0, state["key_tone"] - high // 2)
        return lo, lo + high
    return low, high


def set_filter_edges(low, high):
    """cfg.filter.low()/high()->set(), in the order 7E 01 uses."""
    g = filter_group(state["mode"])
    p = state["filter"][g]
    if g == "am":
        p[1] = max(1, min(high, 6000))
    elif g == "cw":
        # cur_filter_high_reverse: centred on the key tone
        w = 2 * (high - state["key_tone"]) if 2 * state["key_tone"] - high >= 0 else high
        p[1] = max(1, min(w, 6000))
    else:
        if low < p[1]:
            p[0] = max(0, min(low, p[1] - 1)); p[1] = max(p[0] + 1, min(high, 6000))
        else:
            p[1] = max(p[0] + 1, min(high, 6000)); p[0] = max(0, min(low, p[1] - 1))


def bcd4(v):
    return bytes([(v // 1000) << 4 | (v // 100) % 10, ((v // 10) % 10) << 4 | v % 10])

my_id = CONTROL_PORT
remote_id = 0
send_seq = 1
civ_send_seq = 0
auth_seq = 0x30
tok_request = 0
token = 0
client_ctrl = None
client_civ = None
civ_active = False
client_audio = None
audio_rate = 16000


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def hdr(length, ptype, seq):
    return struct.pack("<IHHII", length, ptype, seq, my_id, remote_id)


def next_seq():
    global send_seq
    s = send_seq
    send_seq = 1 if send_seq == 0xFFFF else send_seq + 1
    return s


def control(ptype, seq=0):
    return hdr(0x10, ptype, seq)


def to_bcd(v, digits=10):
    out = bytearray()
    for _ in range((digits + 1) // 2):
        lo = v % 10; v //= 10
        hi = v % 10; v //= 10
        out.append(lo | (hi << 4))
    return bytes(out)


def from_bcd(b):
    v = 0
    for x in reversed(b):
        v = v * 100 + (x >> 4) * 10 + (x & 0x0F)
    return v


def auth_reply(size, request_type):
    """Header + payload fields shared by login reply / token / status."""
    global auth_seq
    b = bytearray(size)
    b[0:16] = hdr(size, 0, next_seq())
    struct.pack_into(">I", b, 0x10, size - 0x10)
    b[0x14] = 0x02                       # requestreply: reply
    b[0x15] = request_type
    struct.pack_into(">H", b, 0x16, auth_seq & 0xFFFF)
    auth_seq += 1
    struct.pack_into("<H", b, 0x1A, tok_request)
    struct.pack_into("<I", b, 0x1C, token)
    return b


def civ_packet(frame):
    global civ_send_seq
    b = bytearray(0x15)
    b[0:16] = hdr(0x15 + len(frame), 0, next_seq())
    b[0x10] = 0xC1
    struct.pack_into("<H", b, 0x11, len(frame))
    struct.pack_into(">H", b, 0x13, civ_send_seq & 0xFFFF)
    civ_send_seq += 1
    return bytes(b) + frame


def civ_frame(dst, cmd, data=b""):
    return bytes([0xFE, 0xFE, dst, RADIO, cmd]) + bytes(data) + b"\xFD"


def send_civ(sock, frame):
    if client_civ and civ_active:
        sock.sendto(civ_packet(frame), client_civ)


def handle_control(sock, b, src):
    global client_ctrl, remote_id, tok_request, token, auth_seq, civ_active, send_seq, civ_send_seq
    n = len(b)
    ptype, = struct.unpack_from("<H", b, 4)
    sentid, = struct.unpack_from("<I", b, 8)

    if ptype == 0 and n == 0x80:
        remote_id = sentid
        tok_request, = struct.unpack_from("<H", b, 0x1A)
        auth_seq = struct.unpack_from(">H", b, 0x16)[0] + 1
        token = 0
        user = b[0x40:0x50].rstrip(b"\0")
        log("login from", src, "user bytes", user.hex(), "name", b[0x60:0x70].rstrip(b"\0").decode(errors="replace"))
        r = auth_reply(0x60, 0x00)
        r[0x40:0x46] = b"WFVIEW"
        sock.sendto(r, client_ctrl)
        return
    if ptype == 0 and n == 0x40:
        new = b[0x15] == 0x02
        remote_id = sentid
        token = struct.unpack_from("<I", b, 0x1C)[0] + 1
        auth_seq = struct.unpack_from(">H", b, 0x16)[0] + 1
        r = auth_reply(0x40, 0x05)
        struct.pack_into(">H", r, 0x24, 0x0798)
        sock.sendto(r, client_ctrl)
        log("token", "new" if new else "renewal", token)
        if new:
            caps = auth_reply(0x42 + 0x66, 0x00)
            struct.pack_into(">H", caps, 0x40, 1)
            caps[0x42 + 0x10:0x42 + 0x15] = b"X6100"
            caps[0x42 + 0x52] = RADIO
            sock.sendto(caps, client_ctrl)
            ci = auth_reply(0x90, 0x03)
            ci[0x2A:0x30] = bytes([0x00, 0x1E, 0xC0, 0xFF, 0xEE, 0x01])
            ci[0x40:0x45] = b"X6100"
            sock.sendto(ci, client_ctrl)
        return
    if ptype == 0 and n == 0x90:
        global audio_rate
        rate = struct.unpack_from(">I", b, 0x74)[0]
        if rate:
            audio_rate = rate
        log("stream request, rx rate", rate)
        r = auth_reply(0x50, 0x03)
        struct.pack_into(">H", r, 0x42, CIV_PORT)
        struct.pack_into(">H", r, 0x46, AUDIO_PORT)
        sock.sendto(r, client_ctrl)
        return

    if n == 0x15 and ptype == 0x07 and b[0x10] == 0:
        r = bytearray(hdr(0x15, 0x07, struct.unpack_from("<H", b, 6)[0])) + b"\x01" + b[0x11:0x15]
        sock.sendto(bytes(r), client_ctrl or src)
        return
    if ptype == 0x05:
        global client_audio
        log("close on control port")
        civ_active = False
        client_audio = None
        client_ctrl = None
        return
    if ptype == 0x03:
        log("are-you-there from", src)
        client_ctrl = src
        remote_id = sentid
        send_seq, civ_send_seq, auth_seq = 1, 0, 0x30
        civ_active = False
        sock.sendto(control(0x04), src)
        sock.sendto(control(0x06, 1), src)
        return
    if ptype == 0x06:
        log("are-you-ready")


def handle_civ(sock, b, src, notify):
    global client_civ, remote_id, civ_active
    n = len(b)
    ptype, = struct.unpack_from("<H", b, 4)
    if n == 0x10:
        if ptype == 0x03:
            client_civ = src
            remote_id = struct.unpack_from("<I", b, 8)[0]
            sock.sendto(control(0x04), src)
            sock.sendto(control(0x06, 1), src)
            log("CI-V handshake")
        return
    if n == 0x15 and ptype == 0x07:
        if b[0x10] == 0:
            r = bytearray(hdr(0x15, 0x07, struct.unpack_from("<H", b, 6)[0])) + b"\x01" + b[0x11:0x15]
            sock.sendto(bytes(r), src)
        return
    if n == 0x16 and b[0x10] != 0xC1:
        if b[0x15] == 0x04:
            r = bytearray(0x16)
            r[0:16] = hdr(0x16, 0, next_seq())
            r[0x10:0x12] = b[0x10:0x12]
            r[0x15] = 0x04
            sock.sendto(bytes(r), src)
            civ_active = True
            log("CI-V open")
        elif b[0x15] == 0x05:
            civ_active = False
            log("CI-V close")
        return
    if n > 0x15 and b[0x10] == 0xC1:
        dlen, = struct.unpack_from("<H", b, 0x11)
        frame = b[0x15:0x15 + dlen]
        # Like cat_lan.cpp before 1KO125 021ffd6: frames shorter than
        # FRAME_ADD_LEN + 2 = 7 bytes (03 / 04 reads…) were silently dropped.
        if OLD_FIRMWARE and len(frame) < 7:
            log("dropped short CI-V frame", frame.hex())
            return
        if frame[0] == 0xFE and frame[-1] == 0xFD:
            resp = process_civ(frame[2:-1], notify)
            if resp:
                send_civ(sock, resp)


def process_civ(body, notify):
    """body = to from cmd data..."""
    src, cmd, data = body[1], body[2], body[3:]
    ok = civ_frame(src, 0xFB)
    with lock:
        if cmd == 0x03:
            return civ_frame(src, 0x03, to_bcd(state["freq"]))
        if cmd == 0x04:
            return civ_frame(src, 0x04, bytes([state["mode"], state["mode"]]))
        if cmd in (0x00, 0x05) and len(data) == 5:
            state["freq"] = from_bcd(data)
            log("set freq", state["freq"])
            notify.append(civ_frame(0, 0x00, to_bcd(state["freq"])))
            return ok
        if cmd == 0x06 and 1 <= len(data) <= 2:
            if data[0] in (0, 1, 2, 3, 5, 7):
                state["mode"] = data[0]
                log("set mode", data[0])
                notify.append(civ_frame(0, 0x01, bytes([data[0]])))
            return ok
        if cmd == 0x25 and data[:1] == b"\x00" and len(data) == 1:
            return civ_frame(src, 0x25, b"\x00" + to_bcd(state["freq"]))
        if cmd == 0x26 and data[:1] == b"\x00" and len(data) == 1:
            return civ_frame(src, 0x26, bytes([0x00, state["mode"], 1 if state["data"] and state["mode"] in (0, 1) else 0, 0x01]))
        if cmd == 0x16 and len(data) >= 1 and data[0] in state["func"]:
            if len(data) == 1:
                return civ_frame(src, 0x16, bytes([data[0], state["func"][data[0]]]))
            state["func"][data[0]] = data[1]
            log("set function %02x" % data[0], data[1])
            return ok
        if cmd == 0x14 and len(data) >= 1 and data[0] in state["level"]:
            if len(data) == 1:     # like handle_ctl_lvl_x14: percent * 255 / 100, BCD big-endian
                v = state["level"][data[0]] * 255 // 100
                return civ_frame(src, 0x14, bytes([data[0], v // 100, ((v // 10) % 10) << 4 | v % 10]))
            if len(data) == 3:
                v = from_bcd(bytes([data[2], data[1]]))
                state["level"][data[0]] = v * 100 // 255
                log("set level %02x" % data[0], state["level"][data[0]])
                return ok
        if cmd == 0x14 and data == b"\x09":
            # Like handle_ctl_lvl_x14: case 0x09 falls through to 0x0a, so
            # the answer is the TX power (5 W -> 128), not the pitch.
            v = 128
            return civ_frame(src, 0x14, bytes([0x09, v // 100, ((v // 10) % 10) << 4 | v % 10]))
        if cmd == 0x1C and data[:1] == b"\x00":
            # handle_ctl_ptt_x1c; set answers 1C 00 FB
            if len(data) == 1:
                return civ_frame(src, 0x1C, bytes([0x00, state["ptt"]]))
            if len(data) == 2:
                on = 1 if data[1] == 1 else 0
                if on and not state["ptt"]:
                    state.update(lan_ptt=True, last_tx_audio=time.monotonic(), tx_samples=0, tx_peak=0)
                if not on and state["ptt"]:
                    log("TX off after %.1f s of audio, peak %d" % (state["tx_samples"] / audio_rate, state["tx_peak"]))
                    state["lan_ptt"] = False
                state["ptt"] = on
                log("PTT", "on" if on else "off")
                return civ_frame(src, 0x1C, b"\x00\xFB")
        if cmd == 0x11:
            # handle_ctl_att_x11: att * 0x20; set clamps into 0..1
            if len(data) == 0:
                return civ_frame(src, 0x11, bytes([state["att"] * 0x20]))
            if len(data) == 1:
                state["att"] = 1 if data[0] else 0
                log("att", state["att"])
                return ok
        if cmd == 0x7E and data[:1] == b"\x05" and not OLD_FIRMWARE:
            # handle_1ko_busy: kill -USR1 <pid> opens/closes an "app" on the radio
            if len(data) != 1:
                return civ_frame(src, 0xFA)
            return civ_frame(src, 0x7E, bytes([0x05, 1 if state.get("busy") else 0]))
        if cmd == 0x7E and data[:1] == b"\x04" and not OLD_FIRMWARE:
            # handle_1ko_txmeter: power follows the TX audio level (5 W at
            # full scale), SWR 1.3, ALC from the level; last values kept in RX
            if len(data) != 1:
                return civ_frame(src, 0xFA)
            if state["ptt"]:
                lvl = min(state.get("tx_peak", 0) / 32767, 1.0)
                state["meter"] = (min(5.0 * lvl / 0.37, 12.0), 1.3, lvl * 6)
            pw, sw, al = state.get("meter", (0.0, 0.0, 0.0))
            b = lambda v, m: bcd4(min(max(int(round(v)), 0), m))
            return civ_frame(src, 0x7E, bytes([0x04, 1 if state["ptt"] else 0]) + b(pw * 10, 9999) + b(sw * 100, 9999) + b(al * 10, 100))
        if cmd == 0x7E and data[:1] == b"\x03" and not OLD_FIRMWARE:
            # handle_1ko_station: one field per request, read only
            if len(data) == 2 and data[1] <= 3:
                raw = state["station"][data[1]].encode("utf-8")
                n = min(len(raw), 32)
                while n < len(raw) and n > 0 and (raw[n] & 0xC0) == 0x80:
                    n -= 1
                text = bytes(ord("?") if (c >= 0xFD or c < 0x20 or c == 0x7F) else c for c in raw[:n])
                return civ_frame(src, 0x7E, bytes([0x03, data[1]]) + text)
            return civ_frame(src, 0xFA)
        if cmd == 0x7E and data[:1] == b"\x02" and not OLD_FIRMWARE:
            d = state["dnf"]
            if len(data) == 1:
                return civ_frame(src, 0x7E, bytes([0x02, d["on"], d["auto"]]) + bcd4(d["center"]) + bcd4(d["width"]))
            if (len(data) == 7 and data[1] <= 1 and data[2] <= 1
                    and all((c >> 4) < 10 and (c & 15) < 10 for c in data[3:])):
                center = from_bcd(bytes([data[4], data[3]]))
                width = from_bcd(bytes([data[6], data[5]]))
                if 100 <= center <= 3000 and 10 <= width <= 100:
                    d.update(on=data[1], auto=data[2], center=center, width=width)
                    log("set notch", d)
                    return ok
        if cmd == 0x7E and data[:1] == b"\x01" and not OLD_FIRMWARE:
            if len(data) == 1:
                low, high = filter_edges()
                return civ_frame(src, 0x7E, b"\x01" + bcd4(low) + bcd4(high))
            if len(data) == 5 and all((c >> 4) < 10 and (c & 15) < 10 for c in data[1:]):
                low = from_bcd(bytes([data[2], data[1]]))
                high = from_bcd(bytes([data[4], data[3]]))
                if low < high <= 6000:
                    set_filter_edges(low, high)
                    log("set filter", filter_edges())
                    return ok
        if cmd == 0x15 and data == b"\x02":
            # S-meter like handle_rd_sqsm_x15: val = dBm * 0.75 + 96, 3 BCD digits big-endian.
            dbm = -118 + random.gauss(0, 1.5)
            for f, level in STATIONS:
                if abs(f - state["freq"]) < 3000:
                    dbm = max(dbm, -121 + (level - 30) * 0.6 + random.gauss(0, 2))
            val = max(0, min(255, int(dbm * 0.75 + 96)))
            return civ_frame(src, 0x15, bytes([0x02, val // 100, ((val // 10) % 10) << 4 | val % 10]))
        if cmd == 0x1A and data == b"\x03":
            # IF filter width code (get_if_bandwidth) of the current width
            low, high = filter_edges()
            w = high - low
            if filter_group(state["mode"]) == "am":
                code = max(0, min(49, round((w - 200) / 200)))
            else:
                code = (w - 50) // 50 if w <= 500 else (w + 400) // 100
                code = max(0, min(40, code))
            return civ_frame(src, 0x1A, bytes([0x03, (code // 10) << 4 | code % 10]))
        if cmd == 0x1A and data[:1] == b"\x06":
            if len(data) == 1:
                return civ_frame(src, 0x1A, bytes([0x06, 1 if state["data"] else 0, 0x01]))
            if state["mode"] in (0, 1):
                state["data"] = data[1] != 0
                log("set data", state["data"])
                notify.append(civ_frame(0, 0x01, bytes([state["mode"]])))
            return ok
        if cmd == 0x27 and data[:1] == b"\x15":
            # scope_streamer.cpp: span = half width; zoom = round(50000 / span),
            # kept to 1, 2, 4, 8 by zoom_validate
            if len(data) == 2:
                return civ_frame(src, 0x27, b"\x15\x00" + to_bcd(50_000 // state["zoom"]))
            span = from_bcd(data[2:7])
            z = max(1, round(50_000 / span)) if span else 1
            state["zoom"] = min(8, 1 << (z.bit_length() - 1))
            log("zoom", state["zoom"])
            return ok
        if cmd == 0x27 and data[:1] in (b"\x10", b"\x11"):
            key = "scope_on" if data[0] == 0x10 else "scope_data"
            if len(data) == 1:
                return civ_frame(src, 0x27, bytes([data[0], 1 if state[key] else 0]))
            state[key] = data[1] != 0
            log(key, state[key])
            return ok
    return civ_frame(src, 0xFA)


# Fixed "stations" (absolute frequencies) so the waterfall shows them moving
# when the app tunes.
STATIONS = [(14_074_000 + 300 * i, 60 + 30 * (i % 3)) for i in range(8)] + [
    (14_060_000, 150), (14_100_000, 120), (7_074_500, 140), (7_040_000, 110)]


def scope_values(center, t, span=FULL_BW):
    lower = center - span // 2
    bw = span / NBINS
    vals = [max(0, min(200, int(30 + random.gauss(0, 6)))) for _ in range(NBINS)]
    for f, level in STATIONS:
        # FT8-like bursts on a 15 s cycle, others steady.
        if 14_074_000 <= f < 14_077_000 and (t % 15) > 12.6:
            continue
        i = int((f - lower) / bw)
        for d in (-1, 0, 1):
            if 0 <= i + d < NBINS:
                vals[i + d] = max(vals[i + d], level - (25 if d else 0))
    return vals


def handle_audio(sock, b, src):
    global client_audio
    n = len(b)
    ptype, = struct.unpack_from("<H", b, 4)
    if n == 0x10:
        if ptype == 0x03:
            if not client_ctrl or client_ctrl[0] != src[0]:
                log("audio: are-you-there from unknown IP, ignored")
                return
            client_audio = src
            sock.sendto(control(0x04), src)
            sock.sendto(control(0x06, 1), src)
            log("audio handshake, streaming at", audio_rate, "Hz")
        elif ptype == 0x05:
            client_audio = None
            log("audio close")
            release_lan_ptt("client closed the audio stream")
        return
    # TX audio from the client (process_audio_packet): ident 0x0080 at 0x10,
    # datalen big-endian at 0x16, then 16-bit LE PCM.
    if n >= 0x18 and struct.unpack_from("<H", b, 0x10)[0] == 0x0080:
        datalen = struct.unpack_from(">H", b, 0x16)[0]
        if 0x18 + datalen <= n:
            pcm = struct.unpack_from("<%dh" % (datalen // 2), b, 0x18)
            with lock:
                state["last_tx_audio"] = time.monotonic()
                state["tx_samples"] += len(pcm)
                state["tx_peak"] = max([state["tx_peak"]] + [abs(v) for v in pcm])
        return
    if n == 0x15 and ptype == 0x07 and b[0x10] == 0:
        r = bytearray(hdr(0x15, 0x07, struct.unpack_from("<H", b, 6)[0])) + b"\x01" + b[0x11:0x15]
        sock.sendto(bytes(r), src)


def release_lan_ptt(reason):
    """cat_lan.cpp lan_ptt_release: only a PTT switched on over the LAN."""
    with lock:
        if state["lan_ptt"] and state["ptt"]:
            state.update(ptt=0, lan_ptt=False)
            log("PTT released:", reason)


def ptt_watchdog_thread():
    """cat_lan.cpp lan_ptt_watchdog: 3 s without TX audio drops the PTT."""
    while True:
        time.sleep(0.1)
        if state["lan_ptt"] and state["ptt"] and time.monotonic() - state["last_tx_audio"] >= 3:
            release_lan_ptt("TX audio stopped for 3 s")


def audio_thread(sock):
    phases = {}
    seq = 0
    per_packet = 592                   # ~27 packets/s at 16 kHz, like the radio
    next_t = time.monotonic()
    while True:
        next_t += per_packet / audio_rate
        delay = next_t - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        else:
            next_t = time.monotonic()
        dst = client_audio
        if not dst:
            seq = 0
            continue
        with lock:
            dial, mode = state["freq"], state["mode"]
        t = time.time()
        tones = []
        for f, level in STATIONS:
            if 14_074_000 <= f < 14_077_000 and (t % 15) > 12.6:
                continue
            af = (dial - f) if mode == 0 else (f - dial)     # LSB inverted
            if mode == 2:                                    # AM: centred
                af = abs(f - dial) + 300
            if 150 < af < 3000:
                tones.append((f, af, 3000 * level / 150))
        samples = []
        for i in range(per_packet):
            v = random.gauss(0, 400)
            for f, af, amp in tones:
                ph = phases.get(f, 0.0)
                v += amp * math.sin(ph)
                phases[f] = ph + 2 * math.pi * af / audio_rate
            samples.append(max(-32768, min(32767, int(v))))
        payload = struct.pack("<%dh" % per_packet, *samples)
        b = bytearray(0x18)
        b[0:16] = struct.pack("<IHHII", 0x18 + len(payload), 0, 0, my_id, remote_id)
        struct.pack_into("<H", b, 0x10, 0x0080)
        struct.pack_into(">H", b, 0x12, seq & 0xFFFF)
        struct.pack_into(">H", b, 0x16, len(payload))
        seq += 1
        sock.sendto(bytes(b) + payload, dst)


def scope_thread(sock):
    while True:
        time.sleep(0.05)   # ~20 frames/s
        with lock:
            on = state["scope_data"]
            center = state["freq"]
            span = FULL_BW // state["zoom"]
        if not (on and civ_active):
            continue
        vals = scope_values(center, time.time(), span)
        frame = civ_frame(0x00, 0x27, bytes([0x00, 0x00, 0x01, 0x01, 0x00]) + to_bcd(center) +
                          to_bcd(span // 2) + b"\x00" + bytes(vals))
        send_civ(sock, frame)


def toggle_busy(*_):
    state["busy"] = not state.get("busy")
    log("radio %s" % ("busy (an app is open)" if state["busy"] else "free"))


def main():
    signal.signal(signal.SIGUSR1, toggle_busy)
    ctrl = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    ctrl.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    ctrl.bind(("0.0.0.0", CONTROL_PORT))
    civ = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    civ.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    civ.bind(("0.0.0.0", CIV_PORT))
    aud = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    aud.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    aud.bind(("0.0.0.0", AUDIO_PORT))
    log("fake X6100 listening on ports", CONTROL_PORT, CIV_PORT, AUDIO_PORT)

    threading.Thread(target=scope_thread, args=(civ,), daemon=True).start()
    threading.Thread(target=audio_thread, args=(aud,), daemon=True).start()
    threading.Thread(target=ptt_watchdog_thread, daemon=True).start()

    def audio_loop():
        while True:
            b, src = aud.recvfrom(65536)
            if len(b) >= 0x10:
                handle_audio(aud, b, src)

    threading.Thread(target=audio_loop, daemon=True).start()

    def civ_loop():
        while True:
            b, src = civ.recvfrom(65536)
            notify = []
            handle_civ(civ, b, src, notify)
            for f in notify:
                send_civ(civ, f)

    threading.Thread(target=civ_loop, daemon=True).start()
    while True:
        b, src = ctrl.recvfrom(65536)
        if len(b) >= 0x10:
            handle_control(ctrl, b, src)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
