// Packets of the Icom-compatible network protocol, as implemented by the
// firmware server (src/cat/lan/cat_lan.cpp + cat_lan_packets.h).
//
// Every packet starts with a 16-byte header, little-endian:
//   0x00 len u32 · 0x04 type u16 · 0x06 seq u16 · 0x08 sentid u32 · 0x0C rcvdid u32
// The "payload" fields of the login/token/conninfo/status packets
// (payloadsize, innerseq, ports, sample rates) are big-endian.
// Offsets below were checked against offsetof() on the firmware structs.

enum LANPacket {
    // Sizes (the server dispatches on them).
    static let controlSize = 0x10
    static let pingSize = 0x15
    static let openCloseSize = 0x16
    static let tokenSize = 0x40
    static let statusSize = 0x50
    static let loginResponseSize = 0x60
    static let loginSize = 0x80
    static let connInfoSize = 0x90
    static let capabilitiesSize = 0x42 + 0x66

    // Header types.
    static let typeData: UInt16 = 0x00
    static let typeRetransmit: UInt16 = 0x01
    static let typeAreYouThere: UInt16 = 0x03
    static let typeIAmHere: UInt16 = 0x04
    static let typeDisconnect: UInt16 = 0x05
    static let typeAreYouReady: UInt16 = 0x06
    static let typePing: UInt16 = 0x07

    /// Marker at 0x10 of a packet that carries CI-V.
    static let civMarker: UInt8 = 0xC1

    static let magicOpen: UInt8 = 0x04
    static let magicClose: UInt8 = 0x05

    // Token request types.
    static let tokenNew: UInt8 = 0x02
    static let tokenRenew: UInt8 = 0x05

    struct Header {
        var type: UInt16
        var seq: UInt16
        var sentID: UInt32
        var receivedID: UInt32
    }

    // MARK: Builders

    static func control(type: UInt16, seq: UInt16, sentID: UInt32, receivedID: UInt32) -> [UInt8] {
        var w = ByteWriter(size: controlSize)
        w.header(type: type, seq: seq, sentID: sentID, receivedID: receivedID)
        return w.bytes
    }

    /// A ping request (reply = 0). The server echoes seq and time.
    static func ping(seq: UInt16, sentID: UInt32, receivedID: UInt32, time: UInt32) -> [UInt8] {
        var w = ByteWriter(size: pingSize)
        w.header(type: typePing, seq: seq, sentID: sentID, receivedID: receivedID)
        w.u8(0x10, 0x00)
        w.u32le(0x11, time)
        return w.bytes
    }

    static func pingReply(to request: [UInt8], sentID: UInt32, receivedID: UInt32) -> [UInt8] {
        var w = ByteWriter(size: pingSize)
        let r = ByteReader(request)
        w.header(type: typePing, seq: r.u16le(0x06), sentID: sentID, receivedID: receivedID)
        w.u8(0x10, 0x01)
        w.u32le(0x11, r.u32le(0x11))
        return w.bytes
    }

    struct Auth {
        var innerSeq: UInt16
        var tokenRequest: UInt16
        var token: UInt32
    }

    private static func authHeader(_ w: inout ByteWriter, seq: UInt16, ids: (UInt32, UInt32),
                                   requestType: UInt8, auth: Auth) {
        w.header(type: typeData, seq: seq, sentID: ids.0, receivedID: ids.1)
        w.u32be(0x10, UInt32(w.bytes.count - 0x10))
        w.u8(0x14, 0x01)                 // requestreply: request
        w.u8(0x15, requestType)
        w.u16be(0x16, auth.innerSeq)
        w.u16le(0x1A, auth.tokenRequest)
        w.u32le(0x1C, auth.token)
    }

    static func login(seq: UInt16, sentID: UInt32, receivedID: UInt32, auth: Auth,
                      username: String, password: String, clientName: String) -> [UInt8] {
        var w = ByteWriter(size: loginSize)
        authHeader(&w, seq: seq, ids: (sentID, receivedID), requestType: 0x00, auth: auth)
        w.put(0x40, Passcode.encode(username), max: 16)
        w.put(0x50, Passcode.encode(password), max: 16)
        w.put(0x60, Array(clientName.utf8), max: 16)
        return w.bytes
    }

    static func token(seq: UInt16, sentID: UInt32, receivedID: UInt32, auth: Auth, requestType: UInt8) -> [UInt8] {
        var w = ByteWriter(size: tokenSize)
        authHeader(&w, seq: seq, ids: (sentID, receivedID), requestType: requestType, auth: auth)
        return w.bytes
    }

    /// The stream request: tells the server we want CI-V (and, later, audio).
    static func connInfo(seq: UInt16, sentID: UInt32, receivedID: UInt32, auth: Auth,
                         guid: [UInt8], radioName: String, username: String,
                         rxAudio: Bool, sampleRate: UInt32, civPort: UInt16, audioPort: UInt16) -> [UInt8] {
        var w = ByteWriter(size: connInfoSize)
        authHeader(&w, seq: seq, ids: (sentID, receivedID), requestType: 0x03, auth: auth)
        w.put(0x20, guid, max: 16)
        w.put(0x40, Array(radioName.utf8), max: 32)
        w.put(0x60, Passcode.encode(username), max: 16)
        w.u8(0x70, rxAudio ? 1 : 0)      // rxenable
        w.u8(0x71, 1)                    // txenable: the app sends TX audio
        w.u8(0x72, 0x04)                 // rxcodec: LPCM 16 bit mono
        w.u8(0x73, 0x04)                 // txcodec
        w.u32be(0x74, sampleRate)
        w.u32be(0x78, sampleRate)
        w.u32be(0x7C, UInt32(civPort))
        w.u32be(0x80, UInt32(audioPort))
        w.u32be(0x84, 150)               // txbuffer (ms)
        w.u8(0x88, 0x01)                 // convert
        return w.bytes
    }

    static func openClose(seq: UInt16, sentID: UInt32, receivedID: UInt32, civSeq: UInt16, open: Bool) -> [UInt8] {
        var w = ByteWriter(size: openCloseSize)
        w.header(type: typeData, seq: seq, sentID: sentID, receivedID: receivedID)
        w.u16le(0x10, 0x01C0)
        w.u16be(0x13, civSeq)
        w.u8(0x15, open ? magicOpen : magicClose)
        return w.bytes
    }

    static func civ(seq: UInt16, sentID: UInt32, receivedID: UInt32, civSeq: UInt16, frame: [UInt8]) -> [UInt8] {
        var w = ByteWriter(size: pingSize + frame.count)
        w.header(type: typeData, seq: seq, sentID: sentID, receivedID: receivedID)
        w.u8(0x10, civMarker)
        w.u16le(0x11, UInt16(frame.count))   // the firmware reads datalen unswapped
        w.u16be(0x13, civSeq)
        w.put(pingSize, frame, max: frame.count)
        return w.bytes
    }

    static let audioHeaderSize = 0x18
    static let audioIdent: UInt16 = 0x0080

    /// Audio data packet to the radio, the same layout it sends
    /// (make_audio_header): length and IDs little-endian, ident 0x0080 at
    /// 0x10, sendseq big-endian at 0x12, datalen big-endian at 0x16, then
    /// 16-bit little-endian mono PCM. The firmware plays it on the TX path
    /// (wfview_player).
    static func audio(sentID: UInt32, receivedID: UInt32, sendSeq: UInt16, samples: [Int16]) -> [UInt8] {
        var w = ByteWriter(size: audioHeaderSize + 2 * samples.count)
        w.header(type: 0, seq: 0, sentID: sentID, receivedID: receivedID)
        w.u16le(0x10, audioIdent)
        w.u16be(0x12, sendSeq)
        w.u16be(0x16, UInt16(2 * samples.count))
        var bytes = w.bytes
        for (i, v) in samples.enumerated() {
            let u = UInt16(bitPattern: v)
            bytes[audioHeaderSize + 2 * i] = UInt8(u & 0xFF)
            bytes[audioHeaderSize + 2 * i + 1] = UInt8(u >> 8)
        }
        return bytes
    }

    // MARK: Parsing

    /// Audio data packet from the radio (audio_packet_t): ident 0x0080 at
    /// 0x10, sendseq big-endian at 0x12, datalen big-endian at 0x16, then
    /// 16-bit little-endian mono PCM.
    static func audioPayload(_ b: [UInt8]) -> (sequence: UInt16, samples: [Int16])? {
        guard b.count > audioHeaderSize else { return nil }
        let r = ByteReader(b)
        guard r.u16le(0x10) == audioIdent else { return nil }
        let length = Int(r.u16be(0x16))
        guard length % 2 == 0, audioHeaderSize + length <= b.count else { return nil }
        var samples = [Int16](repeating: 0, count: length / 2)
        for i in 0..<samples.count {
            let o = audioHeaderSize + 2 * i
            samples[i] = Int16(bitPattern: UInt16(b[o]) | UInt16(b[o + 1]) << 8)
        }
        return (r.u16be(0x12), samples)
    }

    static func header(_ b: [UInt8]) -> Header? {
        guard b.count >= controlSize else { return nil }
        let r = ByteReader(b)
        guard Int(r.u32le(0x00)) == b.count else { return nil }
        return Header(type: r.u16le(0x04), seq: r.u16le(0x06), sentID: r.u32le(0x08), receivedID: r.u32le(0x0C))
    }

    /// The CI-V bytes carried by a data packet on the CI-V port, if any.
    static func civPayload(_ b: [UInt8]) -> [UInt8]? {
        guard b.count > pingSize, b[0x10] == civMarker else { return nil }
        let r = ByteReader(b)
        guard r.u16le(0x04) == typeData else { return nil }
        let len = Int(r.u16le(0x11))
        guard pingSize + len <= b.count else { return nil }
        return Array(b[pingSize..<(pingSize + len)])
    }
}

/// The credential obfuscation used by the protocol (passcode_encode()).
enum Passcode {
    private static let sequence: [UInt8] = {
        var s = [UInt8](repeating: 0, count: 32)
        s += [
            0x47, 0x5d, 0x4c, 0x42, 0x66, 0x20, 0x23, 0x46, 0x4e, 0x57, 0x45, 0x3d, 0x67, 0x76, 0x60, 0x41, 0x62, 0x39, 0x59, 0x2d, 0x68, 0x7e,
            0x7c, 0x65, 0x7d, 0x49, 0x29, 0x72, 0x73, 0x78, 0x21, 0x6e, 0x5a, 0x5e, 0x4a, 0x3e, 0x71, 0x2c, 0x2a, 0x54, 0x3c, 0x3a, 0x63, 0x4f,
            0x43, 0x75, 0x27, 0x79, 0x5b, 0x35, 0x70, 0x48, 0x6b, 0x56, 0x6f, 0x34, 0x32, 0x6c, 0x30, 0x61, 0x6d, 0x7b, 0x2f, 0x4b, 0x64, 0x38,
            0x2b, 0x2e, 0x50, 0x40, 0x3f, 0x55, 0x33, 0x37, 0x25, 0x77, 0x24, 0x26, 0x74, 0x6a, 0x28, 0x53, 0x4d, 0x69, 0x22, 0x5c, 0x44, 0x31,
            0x36, 0x58, 0x3b, 0x7a, 0x51, 0x5f, 0x52,
        ]
        s += [UInt8](repeating: 0, count: 256 - s.count)
        return s
    }()

    static func encode(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        for (i, c) in text.utf8.prefix(16).enumerated() {
            var p = Int(c) + i
            if p > 126 { p = 32 + p % 127 }
            out.append(sequence[p])
        }
        return out
    }
}

struct ByteWriter {
    private(set) var bytes: [UInt8]

    init(size: Int) { bytes = [UInt8](repeating: 0, count: size) }

    mutating func header(type: UInt16, seq: UInt16, sentID: UInt32, receivedID: UInt32) {
        u32le(0x00, UInt32(bytes.count))
        u16le(0x04, type)
        u16le(0x06, seq)
        u32le(0x08, sentID)
        u32le(0x0C, receivedID)
    }

    mutating func u8(_ o: Int, _ v: UInt8) { bytes[o] = v }
    mutating func u16le(_ o: Int, _ v: UInt16) { bytes[o] = UInt8(v & 0xFF); bytes[o + 1] = UInt8(v >> 8) }
    mutating func u16be(_ o: Int, _ v: UInt16) { bytes[o] = UInt8(v >> 8); bytes[o + 1] = UInt8(v & 0xFF) }
    mutating func u32le(_ o: Int, _ v: UInt32) { for i in 0..<4 { bytes[o + i] = UInt8((v >> (8 * UInt32(i))) & 0xFF) } }
    mutating func u32be(_ o: Int, _ v: UInt32) { for i in 0..<4 { bytes[o + i] = UInt8((v >> (8 * UInt32(3 - i))) & 0xFF) } }
    mutating func put(_ o: Int, _ v: [UInt8], max: Int) {
        for (i, b) in v.prefix(max).enumerated() { bytes[o + i] = b }
    }
}

struct ByteReader {
    let b: [UInt8]
    init(_ b: [UInt8]) { self.b = b }

    func u8(_ o: Int) -> UInt8 { b[o] }
    func u16le(_ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o + 1]) << 8 }
    func u16be(_ o: Int) -> UInt16 { UInt16(b[o]) << 8 | UInt16(b[o + 1]) }
    func u32le(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[o + $1]) << (8 * UInt32($1)) } }
    func u32be(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 << 8 | UInt32(b[o + $1]) } }
    func slice(_ o: Int, _ n: Int) -> [UInt8] { Array(b[o..<(o + n)]) }
    func string(_ o: Int, _ n: Int) -> String {
        let raw = b[o..<(o + n)].prefix { $0 != 0 }
        return String(decoding: raw, as: UTF8.self)
    }
}
