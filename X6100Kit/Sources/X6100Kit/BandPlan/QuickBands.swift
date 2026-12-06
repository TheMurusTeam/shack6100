/// Bands for the BAND menu: where to jump to. Taken from the band plan
/// (IARU Region 1 amateur bands, ITU broadcast bands), plus CB and the
/// "freeband" above it. Only what the X6100 receives (0.5–30 MHz, 6 m).
public struct QuickBand: Equatable, Sendable {
    public enum Group: Sendable { case amateur, cb, broadcast }

    public let name: String
    public let lower: Int
    public let upper: Int
    public let group: Group

    public init(name: String, lower: Int, upper: Int, group: Group) {
        self.name = name
        self.lower = lower
        self.upper = upper
        self.group = group
    }

    public func contains(_ hz: Int) -> Bool { hz >= lower && hz <= upper }

    /// In menu order: amateur, CB and freeband, broadcast; each by frequency.
    public static let all: [QuickBand] = amateur + cb + broadcast

    static let receivable = 500_000...54_000_000

    /// "HAM 80m": one entry per band of the plan, from its lowest to its
    /// highest segment.
    public static let amateur: [QuickBand] = {
        var bands: [String: (Int, Int)] = [:]
        for s in BandPlan.region1.segments where s.kind != .broadcast && s.kind != .cb {
            let r = bands[s.band] ?? (s.lower, s.upper)
            bands[s.band] = (min(r.0, s.lower), max(r.1, s.upper))
        }
        return bands
            .map { QuickBand(name: "HAM \($0.key)", lower: $0.value.0, upper: $0.value.1, group: .amateur) }
            .filter { receivable.contains($0.lower) }
            .sorted { $0.lower < $1.lower }
    }()

    /// CB from channel 1 to channel 40, then the freeband above it.
    public static let cb: [QuickBand] = [
        QuickBand(name: "CB", lower: 26_965_000, upper: 27_405_000, group: .cb),
        QuickBand(name: "FREEBAND", lower: 27_415_000, upper: 27_905_000, group: .cb),
    ]

    /// "BCAST 22m" for the 22 m band, "BCAST MW".
    public static let broadcast: [QuickBand] = BandPlan.region1.segments
        .filter { $0.kind == .broadcast && receivable.contains($0.lower) }
        .map { s in
            let name = s.band.hasSuffix("m BC") ? String(s.band.dropLast(3)) : s.band
            return QuickBand(name: "BCAST \(name)", lower: s.lower, upper: s.upper, group: .broadcast)
        }
        .sorted { $0.lower < $1.lower }
}
