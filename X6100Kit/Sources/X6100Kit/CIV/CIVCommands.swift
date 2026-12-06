// The CI-V commands the app sends, and decoding of what the radio sends
// back. Command numbers and payloads follow the firmware handlers in
// src/cat/civ_processor.cpp and src/cat/scope_streamer.cpp.

public enum CIVCommand {
    /// 03. Not answered over the LAN before 1KO125 commit 021ffd6: the
    /// network server dropped CI-V frames shorter than 7 bytes
    /// (cat_lan.cpp), and this one is 6. readSelectedFrequency() works
    /// with every firmware.
    public static func readFrequency() -> CIVFrame { CIVFrame(command: 0x03) }

    /// 25 00: frequency of the selected VFO (7 bytes, works over the LAN).
    public static func readSelectedFrequency() -> CIVFrame { CIVFrame(command: 0x25, payload: [0x00]) }

    /// 26 00: mode, data flag and filter of the selected VFO in one answer
    /// (7 bytes, works over the LAN).
    public static func readSelectedMode() -> CIVFrame { CIVFrame(command: 0x26, payload: [0x00]) }

    public static func setFrequency(_ hz: Int) -> CIVFrame {
        CIVFrame(command: 0x05, payload: BCD.encodeLE(hz))
    }

    /// 04. Same LAN limitation as 03: use readSelectedMode().
    public static func readMode() -> CIVFrame { CIVFrame(command: 0x04) }

    /// 06 <mode>. The firmware keeps the current data flag when the mode
    /// changes, so the data flag is always sent separately with 1A 06.
    public static func setMode(_ mode: OperatingMode) -> CIVFrame {
        CIVFrame(command: 0x06, payload: [mode.civMode])
    }

    /// 1A 03: IF filter width of the current mode (7 bytes, works over the
    /// LAN). The answer is a code, see `FilterWidth`.
    public static func readFilterWidth() -> CIVFrame { CIVFrame(command: 0x1A, payload: [0x03]) }

    /// 16 xx: read an on/off function (7 bytes).
    public static func readFunction(_ f: RadioFunction) -> CIVFrame {
        CIVFrame(command: 0x16, payload: [f.rawValue])
    }

    /// 16 xx 00/01: switch a function.
    public static func setFunction(_ f: RadioFunction, _ on: Bool) -> CIVFrame {
        CIVFrame(command: 0x16, payload: [f.rawValue, on ? 0x01 : 0x00])
    }

    /// 14 xx: read a level (7 bytes); answer 0…255 as 2 BCD bytes.
    public static func readLevel(_ l: RadioLevel) -> CIVFrame {
        CIVFrame(command: 0x14, payload: [l.rawValue])
    }

    /// 14 xx hh ll: set a level, 0…255 as 2 BCD bytes (most significant first).
    public static func setLevel(_ l: RadioLevel, _ value: Int) -> CIVFrame {
        let v = min(max(value, 0), 255)
        return CIVFrame(command: 0x14, payload: [l.rawValue, UInt8(v / 100), UInt8((v / 10) % 10) << 4 | UInt8(v % 10)])
    }

    /// 14 09: CW pitch, 0…255 (see `CWPitch`). Not used: current firmware
    /// answers with the TX power (missing break in handle_ctl_lvl_x14), and
    /// setting it also sets the TX power.
    public static func readCWPitch() -> CIVFrame { CIVFrame(command: 0x14, payload: [0x09]) }

    /// 7E 01: RX filter edges in Hz (1KO125 only; other firmware answers
    /// NG). Answer: 7E 01 LL LL HH HH, each edge 4 BCD digits, most
    /// significant first.
    public static func readFilterEdges() -> CIVFrame { CIVFrame(command: 0x7E, payload: [0x01]) }

    /// 7E 01 LL LL HH HH: set the RX filter edges. The radio applies its
    /// own rules for the mode (AM/FM keep low at 0, CW stays centred on
    /// the pitch) and answers FB; NG for low >= high or high > 6000.
    public static func setFilterEdges(low: Int, high: Int) -> CIVFrame {
        CIVFrame(command: 0x7E, payload: [0x01] + BCD.encodeBE(low, digits: 4) + BCD.encodeBE(high, digits: 4))
    }

    /// 27 15 00 + span: scope zoom. The span is the half width in Hz, 10
    /// BCD digits least significant first; the firmware sets zoom =
    /// round(50 kHz / span), kept to 1, 2, 4 or 8 (scope_streamer.cpp).
    public static func setScopeZoom(_ zoom: Int) -> CIVFrame {
        let z = ScopeZoom.validate(zoom)
        return CIVFrame(command: 0x27, payload: [0x15, 0x00] + BCD.encodeLE(ScopeZoom.fullSpan / 2 / z, digits: 10))
    }

    /// 1C 00: transmit state. Answer 1C 00 00 (RX) or 1C 00 01 (TX).
    public static func readTransmit() -> CIVFrame { CIVFrame(command: 0x1C, payload: [0x00]) }

    /// 1C 00 01 / 1C 00 00: PTT on / off. With 1KO125 64ce8be or later a PTT
    /// switched on over the LAN is released by the radio if no TX audio
    /// arrives for 3 s or the session ends.
    public static func setTransmit(_ on: Bool) -> CIVFrame { CIVFrame(command: 0x1C, payload: [0x00, on ? 0x01 : 0x00]) }

    /// 7E 03 NN: one field of the station identity (1KO125 only; other
    /// firmware answers NG). Answer: 7E 03 NN <text>, the stored string in
    /// UTF-8 without terminator, at most 32 bytes, nothing if not set.
    /// Read only: the radio answers NG to any byte after NN.
    public static func readStation(_ field: StationField) -> CIVFrame {
        CIVFrame(command: 0x7E, payload: [0x03, field.rawValue])
    }

    /// 7E 04: the transmit meters (1KO125 only; other firmware answers
    /// NG). Answer: 7E 04 TX PP PP SS SS AA AA — TX 00/01; power in tenths
    /// of a watt, SWR in hundredths, ALC in tenths, 4 BCD digits each,
    /// most significant first. In RX: the last TX's values.
    public static func readTXMeter() -> CIVFrame { CIVFrame(command: 0x7E, payload: [0x04]) }

    /// 7E 05: whether the radio is busy, i.e. anything other than its main
    /// screen is open (an app, Settings…). Answer: 7E 05 BB, 00 free, 01
    /// busy. 1KO125 only; other firmware answers NG.
    public static func readBusy() -> CIVFrame { CIVFrame(command: 0x7E, payload: [0x05]) }

    /// 7E 02: the notch (1KO125 only; other firmware answers NG).
    /// Answer: 7E 02 ON AU CC CC WW WW — on and AUTO 00/01, centre and
    /// width in Hz, 4 BCD digits each, most significant first.
    public static func readNotch() -> CIVFrame { CIVFrame(command: 0x7E, payload: [0x02]) }

    /// 7E 02 ON AU CC CC WW WW: sets all four notch settings. NG for values
    /// out of the radio's ranges (centre 100–3000, width 10–100).
    public static func setNotch(_ n: NotchState) -> CIVFrame {
        CIVFrame(command: 0x7E, payload: [0x02, n.isOn ? 0x01 : 0x00, n.isAuto ? 0x01 : 0x00]
            + BCD.encodeBE(n.center, digits: 4) + BCD.encodeBE(n.width, digits: 4))
    }

    /// 7E 06: the ATU's state (1KO125 8642c4d or later; other firmware
    /// answers NG). Answer 7E 06 EN MM: EN 01 on, MM 01 a tuning memory
    /// loaded for the antenna and frequency (always 00 with the ATU off).
    public static func readATU() -> CIVFrame { CIVFrame(command: 0x7E, payload: [0x06]) }

    /// 1C 01 00 / 01: ATU off / on, as the radio's ATU key (never TUNE:
    /// nothing goes on the air).
    public static func setATU(_ on: Bool) -> CIVFrame { CIVFrame(command: 0x1C, payload: [0x01, on ? 0x01 : 0x00]) }

    /// 16 12: AGC (1KO125 ea2c860 or later; other firmware answers NG).
    /// Answer 16 12 VV, see `AGCMode`.
    public static func readAGC() -> CIVFrame { CIVFrame(command: 0x16, payload: [0x12]) }

    /// 16 12 VV: sets the AGC of the current VFO and band.
    public static func setAGC(_ a: AGCMode) -> CIVFrame { CIVFrame(command: 0x16, payload: [0x12, a.rawValue]) }

    /// 11: attenuator. Answer 11 00 (off) or 11 20 (on). Over the LAN it
    /// needs 1KO125 021ffd6 or later (6-byte frame).
    public static func readAttenuator() -> CIVFrame { CIVFrame(command: 0x11, payload: []) }

    /// 11 00 / 11 20: attenuator off / on.
    public static func setAttenuator(_ on: Bool) -> CIVFrame { CIVFrame(command: 0x11, payload: [on ? 0x20 : 0x00]) }

    /// 15 02: S-meter (7 bytes, works over the LAN). See `SMeter`.
    public static func readSMeter() -> CIVFrame { CIVFrame(command: 0x15, payload: [0x02]) }

    public static func readDataMode() -> CIVFrame { CIVFrame(command: 0x1A, payload: [0x06]) }

    /// 1A 06 <data on/off> <filter>
    public static func setDataMode(_ on: Bool) -> CIVFrame {
        CIVFrame(command: 0x1A, payload: [0x06, on ? 0x01 : 0x00, 0x01])
    }

    /// 27 10 <00/01>: scope on/off.
    public static func setScope(_ on: Bool) -> CIVFrame {
        CIVFrame(command: 0x27, payload: [0x10, on ? 0x01 : 0x00])
    }

    /// 27 11 <00/01>: scope wave data output on/off.
    public static func setScopeDataOutput(_ on: Bool) -> CIVFrame {
        CIVFrame(command: 0x27, payload: [0x11, on ? 0x01 : 0x00])
    }
}

/// The ATU as the radio's label shows it: on with a tuning memory (white),
/// on without one (orange), off.
public struct ATUState: Equatable, Sendable {
    public var isOn: Bool
    /// A tuning memory loaded for the antenna and frequency (false when off).
    public var isTuned: Bool

    public init(isOn: Bool, isTuned: Bool) {
        self.isOn = isOn
        self.isTuned = isOn && isTuned
    }
}

/// What a frame from the radio means for the app.
public enum CIVEvent: Equatable, Sendable {
    case frequency(Int)                 // 00 (transceive) or 03 (reply)
    case mode(civMode: UInt8)           // 01 (transceive) or 04 (reply)
    case dataMode(Bool)                 // 1A 06 reply
    case modeAndData(civMode: UInt8, data: Bool)   // 26 00 reply
    case filterWidthCode(Int)           // 1A 03 reply (decoded BCD code)
    case sMeter(Int)                    // 15 02 reply, 0…255
    case function(RadioFunction, Bool)  // 16 xx reply
    case level(RadioLevel, Int)         // 14 xx reply, 0…255
    case cwPitch(Int)                   // 14 09 reply, in Hz
    case filterEdges(low: Int, high: Int)   // 7E 01 reply (1KO125), in Hz
    case notch(NotchState)              // 7E 02 reply (1KO125)
    case station(StationField, String)  // 7E 03 reply (1KO125)
    case txMeter(TXMeter)               // 7E 04 reply (1KO125)
    case busy(Bool)                     // 7E 05 reply (1KO125)
    case atu(ATUState)                  // 7E 06 reply (1KO125)
    case attenuator(Bool)               // 11 reply
    case agc(AGCMode)                   // 16 12 reply (1KO125)
    case transmitting(Bool)             // 1C 00 reply
    case scope(payload: [UInt8])        // 27 00 wave data (payload after 27)
    case ok
    case ng
    case other(CIVFrame)

    public init(frame: CIVFrame) {
        let p = frame.payload
        switch frame.command {
        case 0x00, 0x03:
            if p.count == 5, let hz = BCD.decodeLE(p) { self = .frequency(hz) } else { self = .other(frame) }
        case 0x01, 0x04:
            if let m = p.first { self = .mode(civMode: m) } else { self = .other(frame) }
        case 0x25 where p.count == 6 && p[0] == 0x00:
            if let hz = BCD.decodeLE(p[1...]) { self = .frequency(hz) } else { self = .other(frame) }
        case 0x26 where p.count >= 3 && p[0] == 0x00:
            self = .modeAndData(civMode: p[1], data: p[2] != 0)
        case 0x16 where p.count == 2 && p[0] == 0x12:
            if let a = AGCMode(rawValue: p[1]) { self = .agc(a) } else { self = .other(frame) }
        case 0x16 where p.count == 2:
            if let f = RadioFunction(rawValue: p[0]) { self = .function(f, p[1] != 0) } else { self = .other(frame) }
        case 0x7E where p.count == 7 && p[0] == 0x02 && p[1] <= 1 && p[2] <= 1:
            if let c = BCD.decodeBE(p[3...4]), let w = BCD.decodeBE(p[5...6]) {
                self = .notch(NotchState(isOn: p[1] == 1, isAuto: p[2] == 1, center: c, width: w))
            } else { self = .other(frame) }
        case 0x7E where p.count == 2 && p[0] == 0x05 && p[1] <= 1:
            self = .busy(p[1] == 1)
        case 0x7E where p.count == 3 && p[0] == 0x06 && p[1] <= 1 && p[2] <= 1:
            self = .atu(ATUState(isOn: p[1] == 1, isTuned: p[2] == 1))
        case 0x7E where p.count == 8 && p[0] == 0x04 && p[1] <= 1:
            if let pw = BCD.decodeBE(p[2...3]), let sw = BCD.decodeBE(p[4...5]), let al = BCD.decodeBE(p[6...7]) {
                self = .txMeter(TXMeter(isTransmitting: p[1] == 1, power: Double(pw) / 10,
                                        swr: Double(sw) / 100, alc: Double(al) / 10))
            } else { self = .other(frame) }
        case 0x7E where p.count >= 2 && p[0] == 0x03:
            if let field = StationField(rawValue: p[1]) {
                self = .station(field, String(decoding: p[2...], as: UTF8.self))
            } else { self = .other(frame) }
        // 1C 00 xx: the state (00/01). The answer to a set is 1C 00 FB.
        case 0x1C where p.count == 2 && p[0] == 0x00 && p[1] <= 1:
            self = .transmitting(p[1] == 1)
        case 0x11 where p.count == 1:
            self = .attenuator(p[0] != 0)
        case 0x14 where p.count == 3 && p[0] == 0x09:
            if let v = BCD.decodeBE(p[1...]) { self = .cwPitch(CWPitch.hertz(civValue: v)) } else { self = .other(frame) }
        case 0x7E where p.count == 5 && p[0] == 0x01:
            if let low = BCD.decodeBE(p[1...2]), let high = BCD.decodeBE(p[3...4]) {
                self = .filterEdges(low: low, high: high)
            } else { self = .other(frame) }
        case 0x14 where p.count == 3:
            if let l = RadioLevel(rawValue: p[0]), let v = BCD.decodeBE(p[1...]) { self = .level(l, v) } else { self = .other(frame) }
        case 0x15 where p.count == 3 && p[0] == 0x02:
            if let v = BCD.decodeBE(p[1...]) { self = .sMeter(v) } else { self = .other(frame) }
        case 0x1A where p.count == 2 && p[0] == 0x03:
            if let code = BCD.decodeByte(p[1]) { self = .filterWidthCode(code) } else { self = .other(frame) }
        case 0x1A where p.count >= 2 && p[0] == 0x06:
            self = .dataMode(p[1] != 0)
        case 0x27 where p.first == 0x00:
            self = .scope(payload: p)
        case CIVFrame.ok:
            self = .ok
        case CIVFrame.ng:
            self = .ng
        default:
            self = .other(frame)
        }
    }
}

/// IF filter width codes of 1A 03, as the firmware maps them
/// (if_bandwidth_from_ci in civ_processor.cpp).
public enum FilterWidth {
    public static func hertz(code: Int, mode: OperatingMode) -> Int {
        switch mode {
        case .am, .nfm:
            return code * 200 + 200                          // 200 Hz … 10 kHz
        default:
            return code <= 9 ? code * 50 + 50 : code * 100 - 400   // 50 Hz … 3.6 kHz
        }
    }
}

/// S-meter as the firmware reports it on 15 02 (handle_rd_sqsm_x15):
/// value = dBm * 0.75 + 96, stored in a byte. The firmware's own meter
/// (meter.h) puts S1 at -121 dBm and S9 at -73 dBm, 6 dB per S unit.
public enum SMeter {
    public static let s1: Double = -121
    public static let s9: Double = -73
    public static let dbPerSUnit: Double = 6
    /// Lowest level shown (S0).
    public static let floor: Double = -127

    /// dBm from the CI-V value. Values above 200 can only come from a
    /// negative level wrapped into the byte, so they read as the floor.
    public static func dBm(fromCIV value: Int) -> Double {
        guard value <= 200 else { return floor }
        return max((Double(value) - 96) / 0.75, floor)
    }

    /// "S7", "S9", "S9+20"…
    public static func label(dBm: Double) -> String {
        if dBm <= s9 + 0.5 {
            let s = Int(((dBm - s1) / dbPerSUnit).rounded()) + 1
            return "S\(min(max(s, 0), 9))"
        }
        return "S9+\(Int((dBm - s9).rounded()))"
    }
}

/// On/off functions of 16 xx that the firmware supports (handle_ctl_func_x16).
public enum RadioFunction: UInt8, CaseIterable, Sendable {
    case preamp = 0x02
    case noiseBlanker = 0x22
    case noiseReduction = 0x40
}

/// AGC (16 12, 1KO125): Icom's FAST and SLOW codes, AUTO in place of
/// Icom's MID, OFF as 00.
public enum AGCMode: UInt8, CaseIterable, Sendable {
    case off = 0x00
    case fast = 0x01
    case auto = 0x02
    case slow = 0x03

    public var title: String {
        switch self {
        case .off: return "OFF"
        case .fast: return "FAST"
        case .auto: return "AUTO"
        case .slow: return "SLOW"
        }
    }

    /// The order of the radio's AGC key: OFF, SLOW, FAST, AUTO.
    public var next: AGCMode {
        switch self {
        case .off: return .slow
        case .slow: return .fast
        case .fast: return .auto
        case .auto: return .off
        }
    }

    /// As channels.json writes it.
    public init?(name: String) {
        guard let a = AGCMode.allCases.first(where: { $0.title == name.uppercased() }) else { return nil }
        self = a
    }
}

/// Levels of 14 xx that the firmware supports and the app uses
/// (handle_ctl_lvl_x14). On the radio both are 0…100; on CI-V 0…255.
public enum RadioLevel: UInt8, CaseIterable, Sendable {
    case rfGain = 0x02
    case squelch = 0x03
    /// TX power, as a percent of 10 W: 1…100 is 0.1…10 W (the radio's
    /// 0.1 W steps). The firmware keeps watts: set w = value × 10 / 255,
    /// read value = round(w × 255 / 10).
    case rfPower = 0x0A

    /// The range of the percent (power: 0.1 W at least, as on the radio).
    public var range: ClosedRange<Int> { self == .rfPower ? 1 ... 100 : 0 ... 100 }

    /// This level's percent to the CI-V value.
    public func civValue(percent: Int) -> Int {
        let p = min(max(percent, range.lowerBound), range.upperBound)
        guard self == .rfPower else { return Self.civValue(percent: p) }
        return Int((Double(p) * 2.55).rounded(.toNearestOrAwayFromZero))
    }

    /// This level's CI-V value to the percent.
    public func percent(civValue v: Int) -> Int {
        guard self == .rfPower else { return Self.percent(civValue: v) }
        let p = Int((Double(min(max(v, 0), 255)) / 2.55).rounded(.toNearestOrAwayFromZero))
        return min(max(p, range.lowerBound), range.upperBound)
    }

    /// Radio percent (0…100) to the CI-V value, rounded so that the
    /// firmware's value * 100 / 255 gives the same percent back.
    public static func civValue(percent: Int) -> Int {
        let p = min(max(percent, 0), 100)
        return (p * 255 + 99) / 100
    }

    /// The firmware answers percent * 255 / 100 rounded down, so the way
    /// back rounds up to get the same percent.
    public static func percent(civValue: Int) -> Int {
        (min(max(civValue, 0), 255) * 100 + 254) / 255
    }
}
