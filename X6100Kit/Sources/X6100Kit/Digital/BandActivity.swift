import Foundation

/// What is heard on the bands now, from the spots the app already gets
/// (DX Cluster, RBN): per HF band, how many stations of each continent
/// were spotted, counting only the spotters on the station's own continent
/// when it is known (what can be heard from here).
public struct BandActivity: Sendable, Equatable {
    public static let continents = ["EU", "NA", "SA", "AF", "AS", "OC"]
    /// Band (m) and its range in Hz.
    public static let bands: [(meters: Int, range: ClosedRange<Int>)] = [
        (160, 1_800_000 ... 2_000_000), (80, 3_500_000 ... 4_000_000), (60, 5_250_000 ... 5_450_000),
        (40, 7_000_000 ... 7_300_000), (30, 10_100_000 ... 10_150_000), (20, 14_000_000 ... 14_350_000),
        (17, 18_068_000 ... 18_168_000), (15, 21_000_000 ... 21_450_000), (12, 24_890_000 ... 24_990_000),
        (10, 28_000_000 ... 29_700_000), (6, 50_000_000 ... 54_000_000),
    ]

    /// counts[band index][continent index].
    public var counts: [[Int]]
    /// The spots counted (from here, on these bands, DX known).
    public var total: Int
    /// The spots left out: spotted from another continent.
    public var elsewhere: Int

    public static func band(of hz: Int) -> Int? { bands.firstIndex { $0.range.contains(hz) } }

    /// A spotter's callsign without the skimmer's "-#" or a node's "-1".
    static func baseCall(_ s: String) -> String {
        String(s.split(separator: "-").first ?? Substring(s))
    }

    /// `from`: the station's continent ("EU"…), nil to count every spotter.
    public init(spots: [DXSpot], from: String?, dxcc: DXCC = .shared) {
        var counts = Array(repeating: Array(repeating: 0, count: Self.continents.count), count: Self.bands.count)
        var total = 0, elsewhere = 0
        for s in spots {
            guard let b = Self.band(of: s.frequency),
                  let dx = dxcc.lookup(s.call), let c = Self.continents.firstIndex(of: dx.continent) else { continue }
            if let from {
                guard let sp = dxcc.lookup(Self.baseCall(s.spotter)) else { continue }
                if sp.continent != from { elsewhere += 1; continue }
            }
            counts[b][c] += 1
            total += 1
        }
        self.counts = counts
        self.total = total
        self.elsewhere = elsewhere
    }

    /// The band and continent with the most spots, nil if none.
    public var busiest: (meters: Int, continent: String, count: Int)? {
        var best: (Int, Int, Int)?
        for (b, row) in counts.enumerated() {
            for (c, n) in row.enumerated() where n > (best?.2 ?? 0) { best = (b, c, n) }
        }
        return best.map { (Self.bands[$0.0].meters, Self.continents[$0.1], $0.2) }
    }
}
