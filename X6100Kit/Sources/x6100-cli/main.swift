// x6100-cli — connects to the radio from the terminal and prints what it
// receives. Useful to check the LAN link without the app:
//
//   swift run x6100-cli 192.168.1.50
//   swift run x6100-cli 192.168.1.50 --freq 14074000 --mode USB-D --seconds 10
//   swift run x6100-cli 192.168.1.50 --filter 300:2700 --seconds 5   (1KO125)
//   swift run x6100-cli 192.168.1.50 --record rx.wav --seconds 30
//     (the receive audio exactly as it came from the network, before the
//     jitter buffer; rx.wav.packets.txt: one line per packet; rx-heard.wav:
//     what is heard, after the declipper; --no-declip turns it off)
//   swift run -c release x6100-cli ocr FOLDER [--own IU1ABC]
//     (SSTV pictures: the callsigns read by the firmware's networks, as
//     the iPad reads them, in FOLDER/ocr.html; macOS only)

import Dispatch
import Foundation
import Synchronization
import X6100Kit
import WDSPDenoiser

struct Options {
    var host = ""
    var frequency: Int?
    var mode: OperatingMode?
    var seconds: Double = 0
    var filter: FilterEdges?
    var width: Int?
    var notch: NotchState?
    var rttyText: String?
    var attenuator: Bool?
    var zoom: Int?
    var toneSeconds: Double?
    var sessionTest = false
    var record: String?
    var declip = true

    static func parse(_ args: [String]) -> Options? {
        var o = Options()
        var it = args.makeIterator()
        while let a = it.next() {
            switch a {
            case "--freq": guard let v = it.next().flatMap({ Int($0) }) else { return nil }; o.frequency = v
            case "--mode":
                guard let v = it.next(), let m = OperatingMode.allCases.first(where: { $0.label.caseInsensitiveCompare(v) == .orderedSame })
                else { return nil }
                o.mode = m
            case "--filter":
                let parts = (it.next() ?? "").split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2 else { return nil }
                o.filter = FilterEdges(low: parts[0], high: parts[1])
            case "--width": guard let v = it.next().flatMap({ Int($0) }) else { return nil }; o.width = v
            case "--notch":   // ON:AUTO:CENTER:WIDTH, e.g. 1:0:1500:30
                let v = (it.next() ?? "").split(separator: ":").compactMap { Int($0) }
                guard v.count == 4 else { return nil }
                o.notch = NotchState(isOn: v[0] != 0, isAuto: v[1] != 0, center: v[2], width: v[3])
            case "--session-test": o.sessionTest = true
            case "--tx-tone": guard let v = it.next().flatMap({ Double($0) }) else { return nil }; o.toneSeconds = v
            case "--tx-rtty": guard let v = it.next() else { return nil }; o.rttyText = v
            case "--zoom": guard let v = it.next().flatMap({ Int($0) }) else { return nil }; o.zoom = v
            case "--att":
                switch it.next() { case "on": o.attenuator = true; case "off": o.attenuator = false; default: return nil }
            case "--seconds": guard let v = it.next().flatMap({ Double($0) }) else { return nil }; o.seconds = v
            case "--record": guard let v = it.next() else { return nil }; o.record = v
            case "--no-declip": o.declip = false
            default:
                if a.hasPrefix("-") || !o.host.isEmpty { return nil }
                o.host = a
            }
        }
        if o.record != nil, o.seconds <= 0 { o.seconds = 30 }
        return o.host.isEmpty ? nil : o
    }
}

/// The receive audio as it comes from the network (the receiver's sink:
/// packets in order, before the jitter buffer), with the size and arrival
/// time of each packet, written out at the end.
final class StreamRecorder: Sendable {
    private struct State {
        var samples: [Int16] = []
        var packets: [(offset: Int, count: Int, time: Double)] = []
    }
    private let state = Mutex(State())
    private let start = Date()

    func add(_ packet: [Int16]) {
        let t = Date().timeIntervalSince(start)
        state.withLock { s in
            s.packets.append((s.samples.count, packet.count, t))
            s.samples += packet
        }
    }

    func write(to path: String, sampleRate: Int = 16_000) {
        let s = state.withLock { $0 }
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + s.samples.count * 2))
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(s.samples.count * 2))
        s.samples.withUnsafeBytes { d.append(contentsOf: $0) }
        _ = FileManager.default.createFile(atPath: path, contents: d)
        var log = "# packet offset samples arrival_ms\n"
        for (i, p) in s.packets.enumerated() {
            log += "\(i) \(p.offset) \(p.count) \(String(format: "%.2f", p.time * 1000))\n"
        }
        _ = FileManager.default.createFile(atPath: path + ".packets.txt", contents: Data(log.utf8))
        print("recorded \(s.samples.count) samples, \(s.packets.count) packets → \(path) (+ .packets.txt)")
    }
}

@MainActor
final class CLI: RadioObserver {
    let options: Options
    let radio: Radio
    var frames = 0
    var lastReport = Date()
    var commandsSent = false
    var lastAudio = AudioReceiver.Statistics()
    let recorder: StreamRecorder?
    let heardRecorder: StreamRecorder?

    init(options: Options) {
        self.options = options
        radio = Radio()
        recorder = options.record == nil ? nil : StreamRecorder()
        heardRecorder = options.record == nil ? nil : StreamRecorder()
        radio.addObserver(self)
        radio.audio.declipper.isEnabled = options.declip
        if let recorder { radio.audio.setSink { recorder.add($0) } }
        if let heardRecorder {
            radio.audio.setPlaybackProcessor { samples in
                heardRecorder.add(samples)
                return samples
            }
        }
    }

    func start() {
        print("Connecting to \(options.host)…")
        radio.connect(using: LANTransport(configuration: .init(host: options.host)))
        if options.seconds > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + options.seconds) {
                MainActor.assumeIsolated { self.finish() }
            }
        }
    }

    func finish() {
        print("Disconnecting")
        radio.disconnect()
        if let recorder, let path = options.record { recorder.write(to: path) }
        if let heardRecorder, let path = options.record {
            let heard = path.hasSuffix(".wav") ? String(path.dropLast(4)) + "-heard.wav" : path + "-heard.wav"
            heardRecorder.write(to: heard)
        }
        let st = radio.audio.declipper.status
        print("declipper: \(radio.audio.declipper.isEnabled ? "on" : "off"), \(st.active ? "active" : "idle"), ceiling \(st.ceiling), \(st.repaired) samples rebuilt")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }

    func radio(_ radio: Radio, didChangeState state: TransportState) {
        print("state: \(state)")
        if state.isConnected, !commandsSent {
            commandsSent = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    if let f = self.options.frequency { print("set frequency \(f)"); self.radio.setFrequency(f) }
                    if let m = self.options.mode { print("set mode \(m.label)"); self.radio.setMode(m) }
                }
            }
            if options.sessionTest {
                let session = RadioSettingsSession(radio: radio)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    MainActor.assumeIsolated {
                        print("session: enter USB-D, RTTY filter")
                        session.enter(mode: .usbData, filter: RTTYSettings().filterEdges)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    MainActor.assumeIsolated {
                        print("session: exit")
                        session.exit()
                    }
                }
            }
            if let text = options.rttyText {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    MainActor.assumeIsolated {
                        let tx = RTTYTransmission(text: text, settings: RTTYSettings(), mode: self.radio.mode ?? .usbData,
                                                  sampleRate: self.radio.transmitSampleRate)
                        print("TX RTTY 45.45/170, \(String(format: "%.1f", tx.duration)) s: \(tx.text.debugDescription)")
                        self.radio.startTransmit(.audio(tx.samples))
                    }
                }
            }
            if let seconds = options.toneSeconds {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    MainActor.assumeIsolated {
                        print("TX: 1 kHz tone for \(seconds) s")
                        self.radio.transmitTone(frequency: 1000, seconds: seconds)
                    }
                }
            }
            if options.notch != nil || options.attenuator != nil || options.zoom != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    MainActor.assumeIsolated {
                        if let z = self.options.zoom { print("set zoom \(z)x"); self.radio.setScopeZoom(z) }
                        if let a = self.options.attenuator { print("set att \(a ? "on" : "off")"); self.radio.setAttenuator(a) }
                        if let n = self.options.notch {
                            guard self.radio.canSetNotch else { print("notch: this firmware cannot set it"); return }
                            print("set notch \(n)")
                            self.radio.setNotch(n)
                        }
                    }
                }
            }
            if options.filter != nil || options.width != nil {
                // After the 7E 01 probe (and any mode change) has settled.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    MainActor.assumeIsolated {
                        guard self.radio.canSetFilter else { print("filter: this firmware cannot set it"); return }
                        var f = self.options.filter ?? FilterEdges(low: 0, high: 1)
                        if let w = self.options.width, let mode = self.radio.mode {
                            f = FilterGroup(mode).edges(width: w, cwPitch: self.radio.cwPitch)
                            print("pitch \(self.radio.cwPitch.map(String.init) ?? "?"), width \(w)")
                        }
                        print("set filter \(f.low)–\(f.high)")
                        self.radio.setFilterEdges(f)
                    }
                }
            }
        }
    }

    private var lastControls = ""

    func radioDidUpdateTransmit(_ radio: Radio) {
        print("transmit: app \(radio.transmitRequested ? "on" : "off"), radio \(radio.isTransmitting ? "TX" : "RX")")
    }

    func radio(_ radio: Radio, transmitDidStop reason: String) {
        print("transmit stopped: \(reason)")
    }

    func radioDidUpdateControls(_ radio: Radio) {
        let att = radio.attenuator.map { $0 ? "on" : "off" } ?? "?"
        let notch = radio.notch.map { "\($0.isOn ? "on" : "off") auto \($0.isAuto ? "on" : "off") \($0.center) Hz ±\($0.width) Hz" } ?? "?"
        let zoom = radio.scopeZoom.map { "\($0)x" } ?? "?"
        let line = "att: \(att)  zoom: \(zoom)  notch: \(notch)"
        guard line != lastControls else { return }
        lastControls = line
        print(line)
    }

    private var lastMeterPrint = 0.0

    func radioDidUpdateTXMeter(_ radio: Radio) {
        guard let m = radio.txMeter, m.isTransmitting else { return }
        let t = Date().timeIntervalSince1970
        guard t - lastMeterPrint >= 0.5 else { return }
        lastMeterPrint = t
        print(String(format: "tx meter: %.1f W, SWR %.2f, ALC %.1f", m.power, m.swr, m.alc))
    }

    func radioDidUpdateBusy(_ radio: Radio) {
        print("radio: \(radio.isBusy ? "busy (an app is open on the radio)" : "free")")
    }

    func radioDidUpdateStation(_ radio: Radio) {
        if let station = radio.station {
            print("station: \(station.logDescription)")
        } else if radio.supportsStation == false {
            print("station: not supported by this firmware (no 7E 03)")
        }
    }

    func radioDidUpdateFrequency(_ radio: Radio) {
        print("frequency: \(radio.frequency.map(String.init) ?? "?") Hz")
    }

    func radioDidUpdateMode(_ radio: Radio) {
        print("mode: \(radio.mode?.label ?? "?")")
    }

    func radioDidUpdateFilter(_ radio: Radio) {
        if let e = radio.filterEdges {
            print("filter: \(e.low)–\(e.high) Hz (\(e.isExact ? "7E 01" : "estimated"))")
        } else {
            print("filter: ?")
        }
    }

    func radio(_ radio: Radio, didReceive scope: ScopeFrame) {
        frames += 1
        let elapsed = Date().timeIntervalSince(lastReport)
        if elapsed >= 2 {
            let peak = scope.values.max() ?? 0
            let avg = scope.values.reduce(0) { $0 + Int($1) } / max(scope.values.count, 1)
            print(String(format: "scope: %.1f fps, %d bins, %d–%d Hz, avg %d peak %d",
                         Double(frames) / elapsed, scope.values.count, scope.lowerEdge, scope.upperEdge, avg, peak))
            let a = radio.audio.statistics, b = radio.audio.buffer.statistics
            print(String(format: "audio: %.1f pkt/s, %.0f samples/s, lost %d, late %d, buffered %d",
                         Double(a.packets - lastAudio.packets) / elapsed,
                         Double(a.samples - lastAudio.samples) / elapsed, a.lost, a.late, b.buffered))
            lastAudio = a
            let st = radio.audio.declipper.status
            print("declipper: \(st.active ? "active, ceiling \(st.ceiling)" : "idle"), \(st.repaired) samples rebuilt")
            if let s = radio.sMeter {
                print(String(format: "s-meter: %.1f dBm (%@)", s, SMeter.label(dBm: s)))
            }
            frames = 0
            lastReport = Date()
        }
    }
}

// Offline: x6100-cli ocr FOLDER … — the callsigns on SSTV pictures read by
// the firmware's networks, in a page (OCRPage.swift).
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "ocr" {
    exit(runOCRPage(Array(CommandLine.arguments.dropFirst(2))))
}

// Offline: x6100-cli ftx FILE.wav [ft8|ft4|ft2] — decodes one slot from a
// 16-bit mono WAV that starts at the start of the slot.
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "ftx" {
    let args = CommandLine.arguments
    guard let data = FileManager.default.contents(atPath: args[2]) else { print("cannot read \(args[2])"); exit(1) }
    let bytes = [UInt8](data)
    var i = 12, pcm: [Int16] = [], rate = 12_000
    while i + 8 <= bytes.count {
        let id = String(decoding: bytes[i..<(i + 4)], as: UTF8.self)
        let size = Int(bytes[i + 4]) | Int(bytes[i + 5]) << 8 | Int(bytes[i + 6]) << 16 | Int(bytes[i + 7]) << 24
        if id == "fmt " { rate = Int(bytes[i + 12]) | Int(bytes[i + 13]) << 8 | Int(bytes[i + 14]) << 16 }
        if id == "data" {
            let end = min(i + 8 + size, bytes.count)
            pcm = stride(from: i + 8, to: end - 1, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
            break
        }
        i += 8 + size + (size & 1)
    }
    let proto: FTxProtocol = args.count > 3 ? (FTxProtocol.allCases.first { $0.name.lowercased() == args[3].lowercased() } ?? .ft8) : .ft8
    let t0 = Date()
    let decodes = FTxCodec.decode(pcm.map { Float($0) / 32768 }, sampleRate: rate, protocol: proto)
    for d in decodes.sorted(by: { $0.frequency < $1.frequency }) {
        print(String(format: "%3d %+4.1f %4d  %@", d.snr, d.dt, d.frequency, d.text))
    }
    print("\(decodes.count) decoded in \(Int(Date().timeIntervalSince(t0) * 1000)) ms (\(proto.name), \(rate) Hz)")
    exit(0)
}

// Offline: x6100-cli declip IN.wav OUT.wav LOW HIGH — the clipped-peak
// repair (Declipper) on a 16-bit mono 16 kHz WAV, fed in 163-sample packets
// as from the radio; LOW/HIGH: the radio's filter in Hz.
if CommandLine.arguments.count >= 6, CommandLine.arguments[1] == "declip" {
    let args = CommandLine.arguments
    guard let data = FileManager.default.contents(atPath: args[2]),
          let low = Double(args[4]), let high = Double(args[5]) else { print("usage: x6100-cli declip IN.wav OUT.wav LOW HIGH"); exit(2) }
    let bytes = [UInt8](data)
    var i = 12, pcm: [Int16] = []
    while i + 8 <= bytes.count {
        let id = String(decoding: bytes[i..<(i + 4)], as: UTF8.self)
        let size = Int(bytes[i + 4]) | Int(bytes[i + 5]) << 8 | Int(bytes[i + 6]) << 16 | Int(bytes[i + 7]) << 24
        if id == "data" {
            let end = min(i + 8 + size, bytes.count)
            pcm = stride(from: i + 8, to: end - 1, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
            break
        }
        i += 8 + size + (size & 1)
    }
    let d = Declipper()
    d.setBand(low: low, high: high)
    var out: [Int16] = []
    var j = 0
    let start = Date()
    while j < pcm.count { out += d.process(Array(pcm[j..<min(j + 163, pcm.count)])); j += 163 }
    let ms = Date().timeIntervalSince(start) * 1000
    var w = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { w.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { w.append(contentsOf: $0) } }
    w.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + out.count * 2))
    w.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
    w.append(contentsOf: Array("data".utf8)); u32(UInt32(out.count * 2))
    out.withUnsafeBytes { w.append(contentsOf: $0) }
    _ = FileManager.default.createFile(atPath: args[3], contents: w)
    let st = d.status
    print(String(format: "declip: %d in, %d out, ceiling %d, %d samples rebuilt, %.0f ms (%.1f%% of real time)",
                 pcm.count, out.count, st.ceiling, st.repaired, ms, ms / (Double(pcm.count) / 16) * 100))
    exit(0)
}

// Offline: x6100-cli nr IN.wav OUT.wav [dB] — the Mac noise reduction on a
// 16-bit mono WAV, for listening tests.
if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "nr" {
    let args = CommandLine.arguments
    guard let data = FileManager.default.contents(atPath: args[2]) else { print("cannot read \(args[2])"); exit(1) }
    let bytes = [UInt8](data)
    var i = 12, pcm: [Int16] = [], header = Data(bytes[0..<12])
    while i + 8 <= bytes.count {
        let id = String(decoding: bytes[i..<(i + 4)], as: UTF8.self)
        let size = Int(bytes[i + 4]) | Int(bytes[i + 5]) << 8 | Int(bytes[i + 6]) << 16 | Int(bytes[i + 7]) << 24
        if id == "data" {
            let end = min(i + 8 + size, bytes.count)
            pcm = stride(from: i + 8, to: end - 1, by: 2).map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
            break
        }
        header.append(contentsOf: bytes[i..<min(i + 8 + size, bytes.count)])
        i += 8 + size + (size & 1)
    }
    let nr = NeuralNoiseReducer(reductionDB: args.count > 4 ? Double(args[4]) ?? 40 : 40)
    var out: [Int16] = []
    var j = 0
    while j < pcm.count { out += nr.process(Array(pcm[j..<min(j + 320, pcm.count)])); j += 320 }
    var d = header
    d.append(contentsOf: Array("data".utf8))
    withUnsafeBytes(of: UInt32(out.count * 2).littleEndian) { d.append(contentsOf: $0) }
    out.withUnsafeBytes { d.append(contentsOf: $0) }
    // RIFF size
    let riff = UInt32(d.count - 8).littleEndian
    withUnsafeBytes(of: riff) { d.replaceSubrange(4..<8, with: $0) }
    FileManager.default.createFile(atPath: args[3], contents: d)
    print("nr: \(pcm.count) samples, \(nr.reductionDB) dB → \(args[3])")
    exit(0)
}

guard let options = Options.parse(Array(CommandLine.arguments.dropFirst())) else {
    print("usage: x6100-cli <host> [--freq HZ] [--mode LSB|USB|LSB-D|USB-D|CW|CW-R|AM|NFM] [--filter LOW:HIGH | --width HZ] [--notch ON:AUTO:CENTER:WIDTH] [--att on|off] [--zoom 1|2|4|8] [--tx-tone SECONDS] [--tx-rtty TEXT] [--seconds N] [--record FILE.wav] [--no-declip]")
    exit(2)
}

nonisolated(unsafe) var cli: CLI?
MainActor.assumeIsolated {
    cli = CLI(options: options)
    cli?.start()
}
dispatchMain()
