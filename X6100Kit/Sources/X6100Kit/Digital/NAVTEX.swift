#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import NAVTEXLib
import Synchronization

/// NAVTEX and plain SITOR-B (ITU-R M.625 FEC mode B, M.540) with the 1KO125
/// firmware's receiver (NAVTEXLib): characters with their reliability, then
/// bulletins (ZCZC B1B2B3B4 … NNNN) assembled, merged when received again
/// and saved as the radio saves them.
public enum NAVTEX {
    /// Audio centre between the two tones (the dial 1 kHz below the
    /// channel, USB), and the shift.
    public static let audioCentre = 1000.0
    public static let shift = 170.0

    /// The reliability of a received character.
    public enum Quality: UInt8, Sendable {
        /// Received correctly.
        case clean = 0
        /// Taken from the repeated copy (FEC).
        case repeated = 1
        /// Reconstructed: may be wrong.
        case guessed = 2
        /// Lost, shown as '*'.
        case lost = 3
    }

    /// The dial for a channel: 1 kHz below (USB-D, tones around 1000 Hz).
    public static func dialHz(channel hz: Int) -> Int { hz - Int(audioCentre) }
}

// MARK: Receiver

/// What the decoder gives: characters (with '\n'; '*' when lost) and the
/// start and end of the text (sync).
public enum NAVTEXEvent: Sendable {
    case character(UInt8, NAVTEX.Quality)
    case sync(Bool)
}

/// The SITOR-B receiver on the receive audio (16 kHz from the radio).
/// `process` runs on the audio queue; events come on that queue.
///
/// It also measures the tones for the scan: the power of 550–1450 Hz in
/// 25 Hz steps (Goertzel, 20 ms blocks), as the radio's scan does.
public final class NAVTEXReceiver: @unchecked Sendable {
    private let onEvent: @Sendable (NAVTEXEvent) -> Void
    private let rate: Int
    private var rx: OpaquePointer?
    private var buffer: [Float] = []
    private let lock = NSLock()
    private let meter: Mutex<ToneMeter>
    private let synced = Atomic<Bool>(false)

    public init(sampleRate: Int = 16_000, reverse: Bool = false, onEvent: @escaping @Sendable (NAVTEXEvent) -> Void) {
        self.onEvent = onEvent
        self.rate = sampleRate
        self.meter = Mutex(ToneMeter(sampleRate: sampleRate))
        rx = Self.makeDecoder(rate: sampleRate, reverse: reverse, owner: self)
    }

    deinit {
        if let rx { sitorb_destroy(rx) }
    }

    private static func makeDecoder(rate: Int, reverse: Bool, owner: NAVTEXReceiver) -> OpaquePointer? {
        guard let d = sitorb_create(Float(rate), Float(NAVTEX.audioCentre), reverse ? 1 : 0) else { return nil }
        sitorb_set_callback(d, { c, q, user in
            guard let user else { return }
            Unmanaged<NAVTEXReceiver>.fromOpaque(user).takeUnretainedValue().decoded(c, q)
        }, Unmanaged.passUnretained(owner).toOpaque())
        return d
    }

    /// A new decoder (another frequency, Clear): its lock is then surely a
    /// lock on what comes next.
    public func reset(reverse: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        if let rx { sitorb_destroy(rx) }
        rx = Self.makeDecoder(rate: rate, reverse: reverse, owner: self)
        synced.store(false, ordering: .relaxed)
    }

    public var isInSync: Bool { synced.load(ordering: .relaxed) }

    public func process(_ samples: [Int16]) {
        buffer.removeAll(keepingCapacity: true)
        for s in samples { buffer.append(Float(s) / 32768) }
        meter.withLock { m in
            if m.measuring { buffer.withUnsafeBufferPointer { m.add($0) } }
        }
        lock.lock()
        defer { lock.unlock() }
        guard let rx else { return }
        buffer.withUnsafeBufferPointer { sitorb_process(rx, $0.baseAddress, UInt32($0.count)) }
    }

    private func decoded(_ c: Int32, _ q: Int32) {
        if q == NAVTEX_Q_EVENT {
            let on = c == NAVTEX_EV_SYNC_ON
            synced.store(on, ordering: .relaxed)
            onEvent(.sync(on))
            return
        }
        guard c >= 0, c < 256 else { return }
        onEvent(.character(UInt8(c), NAVTEX.Quality(rawValue: UInt8(max(0, min(q, 3)))) ?? .lost))
    }

    // Scan tones

    public func startToneMeasure() {
        meter.withLock { $0.start() }
    }

    /// The best pair of tones 150–175 Hz apart near 1000 Hz: the weaker of
    /// the two over the median of 550–1450 Hz (`tone`), the stronger
    /// (`one`), in dB; nil: too little audio.
    public func endToneMeasure() -> NAVTEXTones? {
        meter.withLock { $0.end() }
    }
}

public struct NAVTEXTones: Sendable {
    public let tone: Double
    public let one: Double
    public let lowHz: Int

    /// The radio's test: both tones 3 dB over the median, or one 10 dB
    /// over it and the other present (a run of one tone).
    public var looksLikeSITORB: Bool { tone >= 3 || (one >= 10 && tone >= 0) }
}

struct ToneMeter {
    static let f0 = 550, step = 25, bins = 37, lowMin = 850, lowMax = 1000
    let block: Int
    var coef: [Float]
    var s1: [Float], s2: [Float]
    var pow: [Double]
    var n = 0, blocks = 0
    var measuring = false

    init(sampleRate: Int) {
        block = max(sampleRate / 50, 1)
        coef = (0..<Self.bins).map { 2 * cosf(2 * .pi * Float(Self.f0 + $0 * Self.step) / Float(sampleRate)) }
        s1 = Array(repeating: 0, count: Self.bins)
        s2 = s1
        pow = Array(repeating: 0, count: Self.bins)
    }

    mutating func start() {
        for b in 0..<Self.bins { s1[b] = 0; s2[b] = 0; pow[b] = 0 }
        n = 0
        blocks = 0
        measuring = true
    }

    mutating func add(_ x: UnsafeBufferPointer<Float>) {
        for v in x {
            for b in 0..<Self.bins {
                let s = v + coef[b] * s1[b] - s2[b]
                s2[b] = s1[b]
                s1[b] = s
            }
            n += 1
            if n == block {
                for b in 0..<Self.bins {
                    pow[b] += Double(s1[b] * s1[b] + s2[b] * s2[b] - coef[b] * s1[b] * s2[b])
                    s1[b] = 0
                    s2[b] = 0
                }
                n = 0
                blocks += 1
            }
        }
    }

    mutating func end() -> NAVTEXTones? {
        measuring = false
        guard blocks >= 5 else { return nil }
        let p = pow
        let med = p.sorted()[Self.bins / 2] + 1e-20
        var tone = -99.0, one = -99.0, low = 0
        var f = Self.lowMin
        while f <= Self.lowMax {
            let l = (f - Self.f0) / Self.step
            let h = l + 6                          // +150 Hz; +175 Hz is h + 1
            let hi = max(p[h], p[h + 1])
            let weak = min(p[l], hi)
            let t = 10 * log10(weak / med)
            let o = 10 * log10(max(p[l], hi) / med)
            if o > one { one = o }
            if t > tone { tone = t; low = f }
            f += Self.step
        }
        return NAVTEXTones(tone: tone, one: one, lowHz: low)
    }
}

// MARK: Bulletins

/// A NAVTEX bulletin (or a plain SITOR-B message), whole.
public struct NAVTEXBulletin: Sendable, Equatable {
    public enum Level: Sendable { case ok, damaged, unreadable }
    /// How a character of the text is shown.
    public enum Mark: Sendable { case plain, guessed, lost, position, repaired }

    /// Station (B1), subject (B2); nil: unknown.
    public var b1: Character?
    public var b2: Character?
    /// Serial 0…99, nil: unknown.
    public var number: Int?
    public var lostHead = false
    public var lostTail = false
    /// A SITOR-B message without ZCZC / NNNN.
    public var isSITOR = false
    public var firstRX: Date
    public var lastRX: Date
    public var receptions = 1
    /// The body, lines separated by '\n'.
    public var text: [UInt8]
    public var qualities: [UInt8]

    /// "MA42", "SB" for a SITOR-B message, "-A--" with what is unknown.
    public var code: String {
        if isSITOR { return "SB" }
        let n = number.map { String(format: "%02d", $0) } ?? "--"
        return "\(b1.map(String.init) ?? "-")\(b2.map(String.init) ?? "-")\(n)"
    }

    /// The subject in words ("Navigational warning"), "" if unknown.
    public var subject: String {
        if isSITOR { return "SITOR-B message" }
        guard let b2, let a = b2.asciiValue else { return "" }
        return String(cString: nb_subject_name(CChar(bitPattern: a)))
    }

    public var quality: Int { withC { Int(nb_quality($0)) } }

    public var level: Level {
        switch withC({ nb_level($0) }) {
        case NB_LEVEL_OK: return .ok
        case NB_LEVEL_DAMAGED: return .damaged
        default: return .unreadable
        }
    }

    /// Station ("NAPOLI RADIO"), date-time group, first two lines of the
    /// message.
    public var summary: (station: String, dtg: String, title: String, title2: String) {
        withC { b in
            let n = 96
            var st = [CChar](repeating: 0, count: n), dtg = st, t1 = st, t2 = st
            nb_summary(b, &st, &dtg, &t1, &t2, Int32(n))
            return (String(cString: st), String(cString: dtg), String(cString: t1), String(cString: t2))
        }
    }

    /// The text as shown (digits put back after a lost FIGS shift) and how
    /// each character is shown, as on the radio.
    public var marked: (text: [UInt8], marks: [Mark]) {
        withC { b in
            let len = text.count
            var fixed = [CChar](repeating: 0, count: max(len, 1))
            var mark = [UInt8](repeating: 0, count: max(len, 1))
            nb_mark_positions(b, &fixed, &mark)
            var out = [UInt8](), marks = [Mark]()
            out.reserveCapacity(len)
            marks.reserveCapacity(len)
            for i in 0..<len {
                let c = UInt8(bitPattern: fixed[i])
                out.append(c)
                if c == 10 { marks.append(.plain); continue }
                let q = qualities[i]
                if q >= NAVTEX.Quality.lost.rawValue || c == 42 { marks.append(.lost) }
                else if mark[i] == UInt8(NB_MARK_FIXED) { marks.append(.repaired) }
                else if q == NAVTEX.Quality.guessed.rawValue { marks.append(.guessed) }
                else if mark[i] == UInt8(NB_MARK_COORD) { marks.append(.position) }
                else { marks.append(.plain) }
            }
            return (out, marks)
        }
    }

    public var string: String { String(decoding: text, as: UTF8.self) }

    // C bridge

    init(_ b: UnsafePointer<nb_bulletin_t>) {
        let m = UnsafeMutablePointer(mutating: b)
        let p = b.pointee
        b1 = p.b1 != 0 ? Character(UnicodeScalar(UInt8(bitPattern: p.b1))) : nil
        b2 = p.b2 != 0 ? Character(UnicodeScalar(UInt8(bitPattern: p.b2))) : nil
        number = p.num >= 0 ? Int(p.num) : nil
        lostHead = p.lost_head
        lostTail = p.lost_tail
        isSITOR = p.sitor
        firstRX = Date(timeIntervalSince1970: TimeInterval(p.first_rx))
        lastRX = Date(timeIntervalSince1970: TimeInterval(p.last_rx))
        receptions = Int(p.receptions)
        let len = Int(max(0, min(p.len, NB_MAX_TEXT)))
        text = nb_text_ptr(m).withMemoryRebound(to: UInt8.self, capacity: len + 1) {
            Array(UnsafeBufferPointer(start: $0, count: len)) }
        qualities = Array(UnsafeBufferPointer(start: nb_q_ptr(m), count: len))
    }

    func fill(_ b: UnsafeMutablePointer<nb_bulletin_t>) {
        memset(b, 0, MemoryLayout<nb_bulletin_t>.size)
        b.pointee.b1 = CChar(bitPattern: b1?.asciiValue ?? 0)
        b.pointee.b2 = CChar(bitPattern: b2?.asciiValue ?? 0)
        b.pointee.num = Int32(number ?? -1)
        b.pointee.lost_head = lostHead
        b.pointee.lost_tail = lostTail
        b.pointee.sitor = isSITOR
        b.pointee.first_rx = time_t(firstRX.timeIntervalSince1970)
        b.pointee.last_rx = time_t(lastRX.timeIntervalSince1970)
        b.pointee.receptions = Int32(receptions)
        let len = min(text.count, Int(NB_MAX_TEXT))
        b.pointee.len = Int32(len)
        let t = nb_text_ptr(b)!
        for i in 0..<len { t[i] = CChar(bitPattern: text[i]) }
        t[len] = 0
        let q = nb_q_ptr(b)!
        for i in 0..<len { q[i] = i < qualities.count ? qualities[i] : 0 }
    }

    func withC<T>(_ body: (UnsafePointer<nb_bulletin_t>) -> T) -> T {
        let b = UnsafeMutablePointer<nb_bulletin_t>.allocate(capacity: 1)
        defer { b.deallocate() }
        fill(b)
        return body(b)
    }

    /// The same bulletin received again: this one improved with `other`.
    public mutating func merge(_ other: NAVTEXBulletin) -> Bool {
        let d = UnsafeMutablePointer<nb_bulletin_t>.allocate(capacity: 1)
        let s = UnsafeMutablePointer<nb_bulletin_t>.allocate(capacity: 1)
        defer { d.deallocate(); s.deallocate() }
        fill(d)
        other.fill(s)
        guard nb_merge(d, s) else { return false }
        self = NAVTEXBulletin(d)
        return true
    }

    /// Writes the file the radio writes (NAVTEX-BULLETIN 1).
    public func save(to url: URL) -> Bool {
        withC { nb_save($0, url.path) }
    }

    public static func load(from url: URL) -> NAVTEXBulletin? {
        let b = UnsafeMutablePointer<nb_bulletin_t>.allocate(capacity: 1)
        defer { b.deallocate() }
        guard nb_load(b, url.path) else { return nil }
        return NAVTEXBulletin(b)
    }
}

/// Turns the characters into bulletins. Used from one thread (the main one
/// in the app); `onBulletin` comes on it.
public final class NAVTEXAssembler {
    private var asm: OpaquePointer?
    public var onBulletin: ((NAVTEXBulletin) -> Void)?

    public init() {
        asm = nb_create({ b, user in
            guard let b, let user else { return }
            let me = Unmanaged<NAVTEXAssembler>.fromOpaque(user).takeUnretainedValue()
            me.onBulletin?(NAVTEXBulletin(b))
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        nb_destroy(asm)
    }

    public func feed(_ e: NAVTEXEvent, now: Date = Date()) {
        let t = time_t(now.timeIntervalSince1970)
        switch e {
        case .character(let c, let q): nb_feed(asm, Int32(c), Int32(q.rawValue), t)
        case .sync(let on): nb_feed(asm, on ? NAVTEX_EV_SYNC_ON : NAVTEX_EV_SYNC_OFF, NAVTEX_Q_EVENT, t)
        }
    }

    /// About once a second: closes a bulletin whose signal is gone.
    public func tick(now: Date = Date()) {
        nb_tick(asm, time_t(now.timeIntervalSince1970))
    }

    /// Closes what is open (decoder stopped or replaced).
    public func flush() {
        nb_flush(asm)
    }

    /// A bulletin (with its ZCZC) is being received.
    public var isActive: Bool { nb_active(asm) }
}

// MARK: Store

/// The bulletins received, newest first, one file each in a folder (the
/// radio's format and names: bul-YYYYMMDD-HHMMSS-B1B2NN.txt; files copied
/// from the radio's /mnt/navtex can be put there). A copy received again
/// improves the one stored. The newest 300 files are kept, older ones
/// deleted except search and rescue / piracy (D).
public final class NAVTEXStore {
    public struct Item: Sendable, Identifiable {
        public var id: String { file }
        public let file: String
        public let code: String
        public let b1: Character?
        public let b2: Character?
        public let subject: String
        public let isSITOR: Bool
        public let lostHead: Bool
        public let lostTail: Bool
        public let lastRX: Date
        public let receptions: Int
        public let quality: Int
        public let level: NAVTEXBulletin.Level
        public let station: String
        public let dtg: String
        public let title: String
        public let title2: String

        init(file: String, _ b: NAVTEXBulletin) {
            self.file = file
            code = b.code
            b1 = b.b1
            b2 = b.b2
            subject = b.subject
            isSITOR = b.isSITOR
            lostHead = b.lostHead
            lostTail = b.lostTail
            lastRX = b.lastRX
            receptions = b.receptions
            quality = b.quality
            level = b.level
            let s = b.summary
            station = s.station
            dtg = s.dtg
            title = s.title
            title2 = s.title2
        }
    }

    public static let listMax = 50
    public static let keepFiles = 300

    public let folder: URL
    public private(set) var items: [Item] = []

    public init(folder: URL) {
        self.folder = folder
        load()
    }

    public func url(of item: Item) -> URL { folder.appendingPathComponent(item.file) }

    public func bulletin(_ item: Item) -> NAVTEXBulletin? { NAVTEXBulletin.load(from: url(of: item)) }

    public func load() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        var files: [(name: String, date: Date)] = []
        for n in names where n.hasPrefix("bul-") {
            if n.hasSuffix(".tmp") { try? fm.removeItem(at: folder.appendingPathComponent(n)); continue }
            guard n.hasSuffix(".txt") else { continue }
            let d = (try? fm.attributesOfItem(atPath: folder.appendingPathComponent(n).path)[.modificationDate]) as? Date
            files.append((n, d ?? .distantPast))
        }
        files.sort { $0.date != $1.date ? $0.date > $1.date : $0.name > $1.name }
        var list: [Item] = []
        for (i, f) in files.enumerated() {
            let u = folder.appendingPathComponent(f.name)
            if list.count < Self.listMax {
                if let b = NAVTEXBulletin.load(from: u) { list.append(Item(file: f.name, b)) }
            } else if i >= Self.keepFiles {
                // too old: deleted, except search and rescue / piracy (D)
                let chars = Array(f.name.dropLast(4))
                if chars.count >= 3, chars[chars.count - 3] == "D" { continue }
                try? fm.removeItem(at: u)
            }
        }
        items = list.sorted { $0.lastRX > $1.lastRX }
    }

    /// A bulletin just received: merged with the copy stored (if it is the
    /// same) or saved as a new one. The item, at the top of the list.
    @discardableResult
    public func add(_ b: NAVTEXBulletin) -> Item {
        let key = b.b1 != nil && b.b2 != nil && b.number != nil
        for (i, c) in items.enumerated() {
            let ckey = c.b1 != nil && c.b2 != nil && c.code.count == 4 && c.code.last!.isNumber
            if key && ckey && c.code != b.code { continue }
            if !key && !ckey { continue }
            guard var stored = bulletin(c), stored.merge(b) else { continue }
            _ = stored.save(to: url(of: c))
            let item = Item(file: c.file, stored)
            items.remove(at: i)
            items.insert(item, at: 0)
            return item
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let num = b.number.map { String(format: "%02d", $0) } ?? "99"
        var name = "bul-\(f.string(from: b.firstRX))-\(b.b1.map(String.init) ?? "X")\(b.b2.map(String.init) ?? "X")\(num).txt"
        var k = 1
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            k += 1
            name = name.replacingOccurrences(of: ".txt", with: "") + "-\(k).txt"
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = b.save(to: folder.appendingPathComponent(name))
        let item = Item(file: name, b)
        items.insert(item, at: 0)
        if items.count > Self.listMax { items.removeLast(items.count - Self.listMax) }
        return item
    }

    /// To the Trash where there is one.
    public func delete(_ item: Item) {
        let u = url(of: item)
        #if canImport(Darwin)
        if (try? FileManager.default.trashItem(at: u, resultingItemURL: nil)) == nil {
            try? FileManager.default.removeItem(at: u)
        }
        #else
        try? FileManager.default.removeItem(at: u)
        #endif
        items.removeAll { $0.file == item.file }
    }
}

// MARK: Frequencies

/// The radio's frequency list (Freq.): NAVTEX MF/HF, SITOR-B coast stations
/// on their own channels, HF MSI worldwide.
public enum NAVTEXFrequencies {
    public enum Section: Sendable { case navtex, msi, stations }

    public struct Group: Sendable {
        public let title: String
        public let section: Section
        public let channels: [(hz: Int, label: String)]
    }

    public static let groups: [Group] = [
        Group(title: "NAVTEX - MF / HF", section: .navtex, channels: [
            (518_000, "MF international (English)"), (490_000, "MF national language"), (4_209_500, "HF NAVTEX")]),
        Group(title: "SITOR-B STATIONS", section: .stations, channels: [
            (8_424_000, "SVO Olympia (GRC)"), (16_830_500, "SVO Olympia (GRC)"),
            (6_322_500, "UDK Murmansk (RUS)"), (8_424_000, "UDK Murmansk (RUS)"), (12_586_000, "UDK Murmansk (RUS)"),
            (8_416_750, "UAT Moscow (RUS)"), (12_578_250, "UAT Moscow (RUS)"),
            (6_425_000, "LGI Hammerfest (NOR)"),
            (6_326_000, "XSG Shanghai (CHN)"), (8_425_500, "XSG Shanghai (CHN)"),
            (12_637_500, "XSG Shanghai (CHN)"), (16_898_500, "XSG Shanghai (CHN)"),
            (4_212_500, "XSV Tianjin (CHN)"), (4_283_000, "XSV Tianjin (CHN)"), (8_417_500, "XSV Tianjin (CHN)"),
            (8_600_000, "XSV Tianjin (CHN)"), (12_581_500, "XSV Tianjin (CHN)"), (12_969_000, "XSV Tianjin (CHN)"),
            (6_333_500, "XSZ Dalian (CHN)"), (8_694_000, "XSZ Dalian (CHN)"),
            (8_515_000, "UFL Vladivostok (RUS)"), (12_955_000, "UFL Vladivostok (RUS)"),
            (4_255_000, "UFH Petropavlovsk (RUS)"), (4_323_000, "UFH Petropavlovsk (RUS)"),
            (6_360_500, "UFH Petropavlovsk (RUS)"), (6_405_000, "UFH Petropavlovsk (RUS)"),
            (8_451_000, "UFH Petropavlovsk (RUS)"), (12_603_000, "UFH Petropavlovsk (RUS)"),
            (17_045_000, "UFH Petropavlovsk (RUS)"),
            (4_345_000, "UFM Nevelsk (RUS)"), (6_323_000, "UFM Nevelsk (RUS)"), (6_334_500, "UFM Nevelsk (RUS)"),
            (8_446_000, "UFM Nevelsk (RUS)"), (12_684_500, "UFM Nevelsk (RUS)"),
            (4_268_000, "PWZ Rio de Janeiro (BRA)"), (6_450_000, "PWZ Rio de Janeiro (BRA)"),
            (8_582_000, "PWZ Rio de Janeiro (BRA)"), (12_711_000, "PWZ Rio de Janeiro (BRA)"),
            (16_976_000, "PWZ Rio de Janeiro (BRA)"),
            (4_247_000, "KPH Pt Reyes (USA) Sat"), (6_324_500, "KPH Pt Reyes (USA) Sat"),
            (6_477_500, "KPH Pt Reyes (USA) Sat"), (8_427_000, "KPH Pt Reyes (USA) Sat"),
            (8_642_000, "KPH Pt Reyes (USA) Sat"), (12_585_500, "KPH Pt Reyes (USA) Sat"),
            (12_808_500, "KPH Pt Reyes (USA) Sat"), (17_016_800, "KPH Pt Reyes (USA) Sat"),
            (22_477_500, "KPH Pt Reyes (USA) Sat"),
            (12_695_500, "KFS S.Francisco (USA) Sat")]),
        Group(title: "HF MSI (SITOR-B) - WORLDWIDE", section: .msi, channels: [
            (4_210_000, "70m"), (6_314_000, "50m"), (8_416_500, "35m"), (12_579_000, "25m"),
            (16_806_500, "18m"), (19_680_500, "15m"), (22_376_000, "13m"), (26_100_500, "11m")]),
    ]

    /// Every frequency once, low to high (the scan's order).
    public static var scanOrder: [Int] {
        Array(Set(groups.flatMap { $0.channels.map(\.hz) })).sorted()
    }

    /// "518", "8416.75"
    public static func khz(_ hz: Int) -> String {
        let k = Double(hz) / 1000
        if hz % 1000 == 0 { return String(format: "%.0f", k) }
        if hz % 100 == 0 { return String(format: "%.1f", k) }
        return String(format: "%.2f", k)
    }
}

// MARK: Scan

/// The radio's scan of the list: each frequency once, in order of
/// frequency, then again from the lowest. On each one: wait for the radio
/// (0.5–1.5 s), 0.5 s of tone measurement; if two SITOR-B tones are there,
/// up to 8 s for the decoder to lock, then up to 15 s for 12 characters
/// received correctly (twice as many as the bad ones). It stops on such a
/// signal, when the frequency is changed by hand or when stopped; once
/// stopped it never starts by itself. Driven by `tick` (main thread) and
/// told of the decoder's characters by `received`.
public final class NAVTEXScan {
    public enum State: Sendable { case off, settle, measure, confirm, text }

    public static let waits: [Double] = [0.5, 0.7, 1.0, 1.2, 1.5]
    static let measure = 0.5, lockTime = 8.0, textTime = 15.0, relock = 3.0
    static let good = 12

    public private(set) var state = State.off
    /// Index in `waits`.
    public var waitIndex = 1
    /// The channel being looked at (Hz), 0 before the first.
    public private(set) var channel = 0
    /// The next start goes on from `channel` (else from the lowest).
    public var resume = false

    /// Tune to a channel (and reset the decoder: a new lock is a lock on it).
    public var tune: ((Int) -> Void)?
    public var startMeasure: (() -> Void)?
    public var endMeasure: (() -> NAVTEXTones?)?
    /// A message for the status line.
    public var message: ((String) -> Void)?
    public var stateChanged: (() -> Void)?

    private let frequencies: [Int]
    private var since = 0.0
    private var dial = 0
    private var synced = false, unsynced = false
    private var unsyncSince: Double?
    private var goodCount = 0, badCount = 0

    public init(frequencies: [Int] = NAVTEXFrequencies.scanOrder) {
        self.frequencies = frequencies
    }

    public var isRunning: Bool { state != .off }

    /// The decoder's events, while scanning.
    public func received(_ e: NAVTEXEvent) {
        guard state != .off else { return }
        switch e {
        case .sync(true): synced = true; unsynced = false
        case .sync(false): unsynced = true
        case .character(_, let q):
            if q == .clean || q == .repeated { goodCount += 1 } else { badCount += 1 }
        }
    }

    public func start(now: Double, fromLowest: Bool = false) {
        if fromLowest || !resume { channel = 0 }
        guard step(now: now) else { return }
        stateChanged?()
    }

    public func stop(_ why: String?) {
        guard state != .off else { return }
        if state == .measure { _ = endMeasure?() }
        state = .off
        resume = true
        stateChanged?()
        if let why { message?(why) }
    }

    private func step(now: Double) -> Bool {
        guard let first = frequencies.first else {
            state = .off
            message?("No frequency in the list")
            return false
        }
        channel = frequencies.first { $0 > channel } ?? first
        synced = false
        unsynced = false
        tune?(channel)
        dial = NAVTEX.dialHz(channel: channel)
        state = .settle
        since = now
        return true
    }

    /// About 20 times a second; `dial`: the radio's frequency now.
    public func tick(now: Double, dial current: Int) {
        guard state != .off else { return }
        if current != dial {
            stop("Scan stopped: frequency changed")
            return
        }
        var t = now - since
        let k = NAVTEXFrequencies.khz(channel)
        if state != .text && synced {
            unsynced = false
            unsyncSince = nil
            goodCount = 0
            badCount = 0
            state = .text
            since = now
            t = 0
        }
        switch state {
        case .settle:
            if t >= Self.waits[waitIndex] {
                startMeasure?()
                state = .measure
                since = now
            }
        case .measure:
            if t >= Self.measure {
                if let tones = endMeasure?(), tones.looksLikeSITORB {
                    state = .confirm
                    since = now
                    message?("Awaiting lock at \(k) kHz")
                } else {
                    _ = step(now: now)
                }
            }
        case .confirm:
            if t >= Self.lockTime { _ = step(now: now) }
        case .text:
            if goodCount >= Self.good && badCount * 2 <= goodCount {
                state = .off
                resume = true
                stateChanged?()
                message?("SITOR-B signal on \(k) kHz")
                return
            }
            var gone = false
            if unsynced {
                if unsyncSince == nil { unsyncSince = now }
                gone = now - (unsyncSince ?? now) >= Self.relock
            } else {
                unsyncSince = nil
            }
            if gone || t >= Self.textTime || (badCount >= 2 * Self.good && badCount > goodCount) {
                _ = step(now: now)
            }
        case .off:
            break
        }
    }
}
