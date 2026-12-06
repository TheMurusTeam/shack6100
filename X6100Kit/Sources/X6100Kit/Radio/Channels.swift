import Foundation

/// A memory channel, as the 1KO125 firmware keeps them (channels.c,
/// /mnt/channels.json on the radio): name, frequency, mode, AGC, PRE, ATT.
public struct Channel: Equatable, Sendable, Identifiable {
    public var id = UUID()
    /// At most 32 characters on the radio (31 + the end).
    public var name: String
    public var frequency: Int
    public var mode: OperatingMode
    public var agc: AGCMode
    public var preamp: Bool
    public var attenuator: Bool

    public static let nameMax = 31

    public init(name: String, frequency: Int, mode: OperatingMode, agc: AGCMode = .auto,
                preamp: Bool = false, attenuator: Bool = false) {
        self.name = String(name.prefix(Self.nameMax))
        self.frequency = frequency
        self.mode = mode
        self.agc = agc
        self.preamp = preamp
        self.attenuator = attenuator
    }

    public static func == (a: Channel, b: Channel) -> Bool {
        a.name == b.name && a.frequency == b.frequency && a.mode == b.mode && a.agc == b.agc
            && a.preamp == b.preamp && a.attenuator == b.attenuator
    }

    /// Mode names of channels.json (CWR without the dash).
    public static func modeName(_ m: OperatingMode) -> String {
        m == .cwr ? "CWR" : m.label
    }

    public static func mode(named s: String) -> OperatingMode? {
        let u = s.uppercased()
        if u == "CWR" { return .cwr }
        return OperatingMode.allCases.first { $0.label == u }
    }
}

/// The channels, in the radio's channels.json format ("version": 1), so
/// the file can go to and come from the radio's SD card. At most 300, as on
/// the radio.
public enum ChannelFile {
    public static let maxChannels = 300

    public enum Failure: Error, LocalizedError {
        case notChannels
        public var errorDescription: String? { "Not a channels.json file" }
    }

    /// Entries the radio would refuse (no name, frequency 0, unknown mode)
    /// are left out, as the radio does; a wrong AGC is AUTO.
    public static func decode(_ data: Data) throws -> [Channel] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["channels"] as? [[String: Any]] else { throw Failure.notChannels }
        var out: [Channel] = []
        for e in list.prefix(maxChannels) {
            guard let name = e["name"] as? String, !name.isEmpty,
                  let f = (e["frequency"] as? NSNumber)?.intValue, f > 0,
                  let ms = e["mode"] as? String, let mode = Channel.mode(named: ms) else { continue }
            let agc = (e["agc"] as? String).flatMap(AGCMode.init(name:)) ?? .auto
            out.append(Channel(name: name, frequency: f, mode: mode, agc: agc,
                               preamp: e["pre"] as? Bool ?? false, attenuator: e["att"] as? Bool ?? false))
        }
        return out
    }

    /// The radio's layout (tabs, keys in its order).
    public static func encode(_ channels: [Channel]) -> Data {
        func quote(_ s: String) -> String {
            var o = "\""
            for u in s.unicodeScalars {
                switch u {
                case "\"": o += "\\\""
                case "\\": o += "\\\\"
                case "\n": o += "\\n"
                case "\t": o += "\\t"
                case "\r": o += "\\r"
                default:
                    if u.value < 0x20 { o += String(format: "\\u%04x", u.value) } else { o.unicodeScalars.append(u) }
                }
            }
            return o + "\""
        }
        var s = "{\n\t\"version\":\t1,\n\t\"channels\":\t["
        let items = channels.prefix(maxChannels).map { c in
            "{\n\t\t\t\"name\":\t\(quote(c.name)),\n\t\t\t\"frequency\":\t\(c.frequency),\n"
                + "\t\t\t\"mode\":\t\(quote(Channel.modeName(c.mode))),\n\t\t\t\"agc\":\t\(quote(c.agc.title)),\n"
                + "\t\t\t\"pre\":\t\(c.preamp),\n\t\t\t\"att\":\t\(c.attenuator)\n\t\t}"
        }
        s += items.joined(separator: ", ")
        s += "]\n}\n"
        return Data(s.utf8)
    }
}

// MARK: EiBi

/// The shortwave broadcast schedule (EiBi, broadcast.csv of the 1KO125
/// firmware: kHz;Time(UTC);Days;ITU;Station;Lng;Target;Remarks;P;Start;Stop),
/// with the radio's rules for what is on the air now
/// (broadcast_db.c).
public final class BroadcastSchedule: @unchecked Sendable {
    public struct Station: Sendable, Equatable {
        public let khz: Double
        public let startMinute: Int
        public let stopMinute: Int
        public let days: String
        public let itu: String
        /// ASCII, as on the radio (accents and EiBi's damaged letters).
        public let name: String
        public let language: String
        public let target: String
        public let remarks: String
        let startDate: String
        let stopDate: String

        public var hz: Int { Int((khz * 1000).rounded()) }

        /// "0600-0700"
        public var time: String {
            String(format: "%02d%02d-%02d%02d", startMinute / 60, startMinute % 60, stopMinute / 60, stopMinute % 60)
        }
    }

    public private(set) var stations: [Station] = []

    public init(url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        load(String(decoding: data, as: UTF8.self))
    }

    public init(text: String) {
        load(text)
    }

    public var isEmpty: Bool { stations.isEmpty }

    private func load(_ text: String) {
        var first = true
        var out: [Station] = []
        out.reserveCapacity(10_000)
        text.enumerateLines { line, _ in
            if first { first = false; return }
            let f = line.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5, let khz = Double(f[0]), khz > 0,
                  let (start, stop) = Self.timeRange(f[1]) else { return }
            let name = Self.ascii(f[4])
            guard !name.isEmpty else { return }
            func at(_ i: Int) -> String { i < f.count ? f[i] : "" }
            out.append(Station(khz: khz, startMinute: start, stopMinute: stop, days: at(2), itu: at(3), name: name,
                               language: at(5), target: at(6), remarks: at(7), startDate: at(9), stopDate: at(10)))
        }
        stations = out
    }

    /// The stations on the air now within `tolerance` Hz of `hz`, the
    /// nearest first (2 kHz: the radio's Broadcast Info).
    public func onAir(at hz: Int, tolerance: Int = 2000, now: Date = Date()) -> [Station] {
        let (utc, minute) = Self.utc(now)
        return stations.enumerated()
            .filter { abs($0.element.khz * 1000 - Double(hz)) <= Double(tolerance) && Self.onAir($0.element, utc, minute) }
            .sorted { a, b in
                let da = abs(a.element.hz - hz), db = abs(b.element.hz - hz)
                return da != db ? da < db : a.offset < b.offset
            }
            .map(\.element)
    }

    /// The frequencies (each once, low to high) between `low` and `high`
    /// Hz; `onAirNow`: only those of stations on the air now.
    public func frequencies(from low: Int, to high: Int, onAirNow: Bool, now: Date = Date()) -> [Int] {
        let (utc, minute) = Self.utc(now)
        var set = Set<Int>()
        for s in stations where s.hz >= low && s.hz <= high {
            if onAirNow && !Self.onAir(s, utc, minute) { continue }
            set.insert(s.hz)
        }
        return set.sorted()
    }

    // The radio's rules

    static func utc(_ d: Date) -> (DateComponents, Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.month, .day, .weekday, .hour, .minute], from: d)
        return (c, (c.hour ?? 0) * 60 + (c.minute ?? 0))
    }

    static func onAir(_ s: Station, _ utc: DateComponents, _ minute: Int) -> Bool {
        guard timeActive(minute, s.startMinute, s.stopMinute) else { return false }
        // 0 = Sunday, as tm_wday
        var wday = (utc.weekday ?? 1) - 1
        // After midnight, a schedule crossing it belongs to the day it started.
        if s.startMinute > s.stopMinute && minute < s.stopMinute { wday = (wday + 6) % 7 }
        guard daysActive(s.days, wday) else { return false }
        return dateActive(s.startDate, s.stopDate, month: utc.month ?? 1, day: utc.day ?? 1)
    }

    static func hhmm(_ s: Substring) -> Int? {
        let d = Array(s.utf8)
        guard d.count >= 4, d[0..<4].allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        let hh = Int(d[0] - 48) * 10 + Int(d[1] - 48), mm = Int(d[2] - 48) * 10 + Int(d[3] - 48)
        if hh == 24 && mm == 0 { return 1440 }
        guard hh <= 23, mm <= 59 else { return nil }
        return hh * 60 + mm
    }

    static func timeRange(_ s: String) -> (Int, Int)? {
        let u = Array(s.utf8)
        guard u.count >= 9, u[4] == UInt8(ascii: "-") else { return nil }
        let sub = Substring(s)
        guard let a = hhmm(sub.prefix(4)), let b = hhmm(sub.dropFirst(5).prefix(4)) else { return nil }
        return (a, b)
    }

    static func timeActive(_ now: Int, _ start: Int, _ stop: Int) -> Bool {
        if start == 0 && stop == 1440 { return true }
        if start < stop { return now >= start && now < stop }
        if start > stop { return now >= start || now < stop }
        return true
    }

    static let dayNames = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]

    static func daysActive(_ days: String, _ today: Int) -> Bool {
        if days.isEmpty || days == "irr" || days == "Test" { return true }
        if days.allSatisfy({ $0.isNumber || $0 == "," }) {
            let eibi = today == 0 ? 7 : today       // 1 = Monday … 7 = Sunday
            return days.contains(Character(String(eibi)))
        }
        let c = Array(days)
        var i = 0
        func token(_ at: Int) -> Int? {
            guard at + 1 < c.count else { return nil }
            return dayNames.firstIndex(of: String(c[at...at + 1]))
        }
        while i < c.count {
            while i < c.count && (c[i] == "," || c[i] == " ") { i += 1 }
            guard i < c.count else { break }
            guard let a = token(i) else { i += 1; continue }
            i += 2
            if i < c.count && c[i] == "-", let b = token(i + 1) {
                if a <= b ? (today >= a && today <= b) : (today >= a || today <= b) { return true }
                i += 3
                continue
            }
            if today == a { return true }
        }
        return false
    }

    static func monthDay(_ s: String) -> Int? {
        let d = Array(s.utf8)
        guard d.count >= 4, d[0] != UInt8(ascii: "["), d[0..<4].allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        let day = Int(d[0] - 48) * 10 + Int(d[1] - 48), mon = Int(d[2] - 48) * 10 + Int(d[3] - 48)
        guard (1...31).contains(day), (1...12).contains(mon) else { return nil }
        return mon * 100 + day
    }

    static func dateActive(_ a: String, _ b: String, month: Int, day: Int) -> Bool {
        let start = monthDay(a), stop = monthDay(b)
        let now = month * 100 + day
        switch (start, stop) {
        case (nil, nil): return true
        case let (s?, e?): return s <= e ? (now >= s && now <= e) : (now >= s || now <= e)
        case let (s?, nil): return now >= s
        case let (nil, e?): return now <= e
        }
    }

    /// The radio's ASCII for station names (sanitize_station_name).
    static func ascii(_ s: String) -> String {
        var o = ""
        for u in s.unicodeScalars {
            if let c = asciiChar(u.value) { o.append(c) }
        }
        return o.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
    }

    static func asciiChar(_ cp: UInt32) -> Character? {
        if cp >= 0x20 && cp <= 0x7E { return Character(UnicodeScalar(UInt8(cp))) }
        switch cp {
        case 0xC0...0xC6: return "A"
        case 0xC7: return "C"
        case 0xC9...0xCB: return "E"
        case 0xCE, 0xCF: return "I"
        case 0xD0: return "D"
        case 0xD1: return "N"
        case 0xD2: return "n"           // MacRoman damage for ñ
        case 0xD3...0xD6, 0xD8: return "O"
        case 0xD9: return "o"           // ô
        case 0xDA, 0xDC: return "U"
        case 0xDD: return "Y"
        case 0xDE: return "T"
        case 0xDF: return "s"
        case 0xE0...0xE6: return "a"
        case 0xE7: return "c"
        case 0xE8...0xEB: return "e"
        case 0xEC...0xEF: return "i"
        case 0xF0: return "d"
        case 0xF1: return "n"
        case 0xF2...0xF6, 0xF8: return "o"
        case 0xF9...0xFC: return "u"
        case 0xFD, 0xFF: return "y"
        case 0xB7: return "a"
        case 0xC8: return "e"
        case 0xCD: return "e"
        case 0xDB: return "o"
        case 0xCC: return "i"
        case 0xAF: return "o"
        case 0xAC: return "A"
        case 0x2D9: return "o"
        case 0x0A, 0x0D: return nil
        default: return "?"
        }
    }
}
