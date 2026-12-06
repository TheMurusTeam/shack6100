#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import DSCLib
import Synchronization

/// A DSC call (ITU-R M.493) as the 1KO125 firmware's decoder reads it
/// (DSCLib): who calls whom, what for, and how well it was received.
/// Codable: the calls are kept on disk (ShackCore DSCArchive).
public struct DSCCall: Sendable, Identifiable, Codable {
    public enum Category: Sendable, Codable { case unknown, routine, safety, urgency, distress, selfTest }
    public enum Kind: Sendable, Codable { case unknown, ship, coast, group, allShips, area, sarAircraft, beacon }
    public enum Highlight: Sendable, Codable { case none, ok, bad }

    public struct Field: Sendable, Codable {
        public let key: String
        public let value: String
        public let highlight: Highlight
    }

    /// Number in the session (#1, #2…), given by the receiver.
    public let id: Int
    /// When it ended (seconds since 1970, UTC).
    public let time: Double
    /// The DSC channel it was received on (Hz, the channel's frequency).
    public let channelHz: Int

    public let category: Category
    /// "DISTRESS", "SAFETY", "SELF TEST"…
    public let categoryName: String
    /// "INDIVIDUAL", "ALL SHIPS"…
    public let formatName: String
    public let fromKind: Kind
    public let toKind: Kind
    /// MMSI (with '?' for unreadable digits) or text.
    public let fromID: String
    public let toID: String
    /// "Greece - coast"
    public let fromWhere: String
    public let toWhere: String
    /// What the call says, on one line.
    public let summary: String
    /// End of sequence: 117 (ack required), 122 (acknowledgement), 127, -1.
    public let endOfSequence: Int
    /// The error check verified, and the decoder trusts the call.
    public let isVerified: Bool
    /// The error check could not be computed (some character missing).
    public let eccUnknown: Bool
    public let fields: [Field]
    /// Ship in distress (relay, acknowledgement), "" if none.
    public let distressID: String

    public let rawTotal: Int
    public let rawValid: Int
    public let repaired: Int
    /// Audio centre of the demodulator that decoded it (Hz).
    public let audioCentre: Double

    let symbols: [Int32]

    /// Share of the received characters that passed their check (%).
    public var quality: Int { rawTotal > 0 ? (rawValid * 100 + rawTotal / 2) / rawTotal : 0 }

    /// One or two plain sentences that say what the call means, with the
    /// names of the stations where known.
    public func explanation(fromName: String?, toName: String?, distressName: String?) -> String {
        var info = dsc_info_t()
        symbols.withUnsafeBufferPointer { dsc_format_parse($0.baseAddress, Int32($0.count), &info) }
        var out = [CChar](repeating: 0, count: 1024)
        dsc_explain(&info, fromName, toName, distressName, channelHz, &out, out.count)
        return String(cString: out)
    }
}

extension DSCCall {
    init(id: Int, time: Double, channelHz: Int, message m: dsc_message_t) {
        var sym = withUnsafeBytes(of: m.sym) { Array($0.bindMemory(to: Int32.self).prefix(Int(m.n))) }
        if sym.count > Int(DSC_MAX_SYMBOLS) { sym = Array(sym.prefix(Int(DSC_MAX_SYMBOLS))) }
        var info = dsc_info_t()
        sym.withUnsafeBufferPointer { dsc_format_parse($0.baseAddress, Int32($0.count), &info) }

        self.id = id
        self.time = time
        self.channelHz = channelHz
        symbols = sym
        category = Self.category(info.cat)
        categoryName = Self.string(info.cat_name)
        formatName = Self.string(info.fmt_name)
        fromKind = Self.kind(info.from_kind)
        toKind = Self.kind(info.to_kind)
        fromID = Self.string(info.from_id)
        toID = Self.string(info.to_id)
        fromWhere = Self.string(info.from_where)
        toWhere = Self.string(info.to_where)
        summary = Self.string(info.line2)
        endOfSequence = Int(info.eos)
        // As the firmware: the error check verifies a call only if the
        // decoder trusts it (two wrong characters can cancel out).
        isVerified = info.ecc_ok && m.verified
        eccUnknown = !isVerified && (info.ecc_calc < 0 || (info.ecc_ok && !m.verified))
        distressID = Self.string(info.dis_id)
        rawTotal = Int(m.raw_total)
        rawValid = Int(m.raw_valid)
        repaired = Int(m.repaired)
        audioCentre = Double(m.center_hz)
        var fields: [Field] = []
        withUnsafeBytes(of: info.fields) { raw in
            let f = raw.bindMemory(to: dsc_field_t.self)
            for i in 0..<min(Int(info.nfields), f.count) {
                fields.append(Field(key: Self.string(f[i].key), value: Self.string(f[i].val),
                                    highlight: f[i].hl == DSC_HL_OK ? .ok : f[i].hl == DSC_HL_BAD ? .bad : .none))
            }
        }
        self.fields = fields
    }

    static func string<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    static func category(_ c: dsc_cat_t) -> Category {
        switch c {
        case DSC_CAT_ROUTINE: return .routine
        case DSC_CAT_SAFETY: return .safety
        case DSC_CAT_URGENCY: return .urgency
        case DSC_CAT_DISTRESS: return .distress
        case DSC_CAT_SELFTEST: return .selfTest
        default: return .unknown
        }
    }

    static func kind(_ k: dsc_kind_t) -> Kind {
        switch k {
        case DSC_KIND_SHIP: return .ship
        case DSC_KIND_COAST: return .coast
        case DSC_KIND_GROUP: return .group
        case DSC_KIND_ALL: return .allShips
        case DSC_KIND_AREA: return .area
        case DSC_KIND_SAR: return .sarAircraft
        case DSC_KIND_BEACON: return .beacon
        default: return .unknown
        }
    }
}

/// Stations: names from the ships database, countries and flags from the
/// MID of the MMSI.
public enum DSCStations {
    private static let opened = Mutex<Int?>(nil)

    /// Opens the ships database (dsc_ships.bin); returns how many stations
    /// it has (0: none). Once is enough.
    @discardableResult
    public static func openDatabase(path: String) -> Int {
        opened.withLock { n in
            if let n { return n }
            path.withCString { p in
                // The path must outlive the call: keep a copy.
                let copy = strdup(p)
                dsc_ships_set_path(copy)
            }
            let count = Int(dsc_ships_open())
            n = count
            return count
        }
    }

    public struct Station: Sendable {
        public let name: String
        public let callSign: String
        public let type: String
    }

    /// Name, call sign and type of an MMSI, nil if not in the database.
    public static func lookup(_ mmsi: String) -> Station? {
        guard mmsi.utf8.count == 9 else { return nil }
        var s = dsc_ship_t()
        let found = opened.withLock { _ in mmsi.withCString { dsc_ship_lookup($0, &s) } }
        guard found else { return nil }
        return Station(name: String(cString: s.name), callSign: String(cString: s.call), type: String(cString: s.type))
    }

    /// ISO 3166 code of the country of an MMSI ("it"), nil if unknown.
    public static func iso(of mmsi: String) -> String? {
        var mid: Int32 = -1
        let kind = mmsi.withCString { dsc_mmsi_kind($0, &mid) }
        guard kind != DSC_KIND_ALL, kind != DSC_KIND_AREA, kind != DSC_KIND_UNKNOWN, mid > 0,
              let p = dsc_mid_iso(mid) else { return nil }
        return String(cString: p)
    }

    /// The flag of an MMSI's country, as an emoji ("" if unknown).
    public static func flag(of mmsi: String) -> String {
        iso(of: mmsi).map(DXCC.flag(iso:)) ?? ""
    }
}

/// Receives DSC: the firmware's decoder on the receive audio (tones
/// around 1000 Hz, the dial 1 kHz below the channel, USB).
///
/// `process` runs on the audio queue; calls come on that queue (`onCall`).
public final class DSCReceiver: @unchecked Sendable {
    public static let audioCentre = 1000.0
    public static let shift = 170.0

    private let onCall: @Sendable (DSCCall) -> Void
    private var decoder: OpaquePointer?
    private var buffer: [Float] = []
    private let state = Mutex<(channel: Int, next: Int, time: Double)>((0, 1, 0))

    public init(sampleRate: Int = 16_000, onCall: @escaping @Sendable (DSCCall) -> Void) {
        self.onCall = onCall
        let context = Unmanaged.passUnretained(self).toOpaque()
        decoder = dsc_decoder_create(Int32(sampleRate), { msg, user in
            guard let msg, let user else { return }
            let me = Unmanaged<DSCReceiver>.fromOpaque(user).takeUnretainedValue()
            me.decoded(msg.pointee)
        }, context)
    }

    deinit {
        if let decoder { dsc_decoder_destroy(decoder) }
    }

    /// The channel being received (Hz): stamped on the calls.
    public var channelHz: Int {
        get { state.withLock { $0.channel } }
        set { state.withLock { $0.channel = newValue } }
    }

    /// The number the next call gets (to go on from calls kept elsewhere).
    public var nextNumber: Int {
        get { state.withLock { $0.next } }
        set { state.withLock { $0.next = newValue } }
    }

    /// Adds received audio; `time`: now (seconds since 1970).
    public func process(_ samples: [Int16], time: Double) {
        guard let decoder else { return }
        state.withLock { $0.time = time }
        buffer.removeAll(keepingCapacity: true)
        for s in samples { buffer.append(Float(s) / 32768) }
        buffer.withUnsafeBufferPointer { dsc_decoder_process(decoder, $0.baseAddress, Int32($0.count)) }
    }

    /// A call still being received is given out as it is (channel change).
    public func flush() {
        guard let decoder else { return }
        dsc_decoder_flush(decoder)
    }

    private func decoded(_ m: dsc_message_t) {
        let (channel, number, time) = state.withLock { s -> (Int, Int, Double) in
            let n = s.next
            s.next += 1
            return (s.channel, n, s.time)
        }
        onCall(DSCCall(id: number, time: time, channelHz: channel, message: m))
    }
}

/// The DSC channels, as the firmware lists them.
public enum DSCChannels {
    public enum Section: Sendable { case distress, worldwide, regional }

    public struct Group: Sendable {
        public let title: String
        public let section: Section
        public let channels: [(hz: Int, label: String)]
    }

    public static let groups: [Group] = [
        Group(title: "DISTRESS & SAFETY - WORLDWIDE", section: .distress, channels: [
            (2_187_500, "MF"), (4_207_500, "70m"), (6_312_000, "50m"),
            (8_414_500, "35m"), (12_577_000, "25m"), (16_804_500, "18m")]),
        Group(title: "SHIP TO SHIP - WORLDWIDE", section: .worldwide, channels: [(2_177_000, "MF")]),
        Group(title: "SHIP TX - WORLDWIDE", section: .worldwide, channels: [
            (2_189_500, "MF"), (4_208_000, "70m"), (6_312_500, "50m"), (8_415_000, "35m"),
            (12_577_500, "25m"), (16_805_000, "18m"), (18_898_500, "16m"),
            (22_374_500, "13m"), (25_208_500, "12m")]),
        Group(title: "COAST TX - WORLDWIDE", section: .worldwide, channels: [
            (2_177_000, "MF"), (4_219_500, "70m"), (6_331_000, "50m"), (8_436_500, "35m"),
            (12_657_000, "25m"), (16_903_000, "18m"), (19_703_500, "15m"),
            (22_444_000, "13m"), (26_121_000, "11m")]),
        Group(title: "SHIP TX - REGIONAL: MED & OTHER SEAS", section: .regional, channels: [
            (4_209_000, "70m"), (6_313_500, "50m"), (8_416_000, "35m"), (12_578_500, "25m"),
            (16_806_000, "18m"), (18_899_500, "16m"), (22_375_500, "13m"), (25_209_500, "12m")]),
        Group(title: "COAST TX - REGIONAL: MED & OTHER SEAS", section: .regional, channels: [
            (4_220_500, "70m"), (6_332_000, "50m"), (8_437_500, "35m"), (12_658_000, "25m"),
            (16_904_000, "18m"), (19_704_500, "15m"), (22_445_000, "13m"), (26_122_000, "11m")]),
        Group(title: "SHIP TX - REGIONAL: ATLANTIC & CARIBBEAN", section: .regional, channels: [
            (4_208_500, "70m"), (6_313_000, "50m"), (8_415_500, "35m"), (12_578_000, "25m"),
            (16_805_500, "18m"), (18_899_000, "16m"), (22_375_000, "13m"), (25_209_000, "12m")]),
        Group(title: "COAST TX - REGIONAL: ATLANTIC & CARIBBEAN", section: .regional, channels: [
            (4_220_000, "70m"), (6_331_500, "50m"), (8_437_000, "35m"), (12_657_500, "25m"),
            (16_903_500, "18m"), (19_704_000, "15m"), (22_444_500, "13m"), (26_121_500, "11m")]),
    ]

    /// The dial frequency for a channel: 1 kHz below (USB, tones around
    /// 1000 Hz).
    public static func dialHz(channel hz: Int) -> Int { hz - Int(DSCReceiver.audioCentre) }
}
