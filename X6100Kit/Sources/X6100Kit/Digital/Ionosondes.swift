import Foundation

/// The world's ionosondes as KC2G collects them (prop.kc2g.com, from GIRO
/// and other networks): per station the last measure of the F2 layer,
/// MUF(3000 km) and sporadic E. Fetched by the app every 15 minutes.
public struct Ionosonde: Sendable, Equatable {
    public var name: String
    public var code: String
    public var latitude: Double
    /// −180…180 (the feed gives 0…360).
    public var longitude: Double
    public var time: Date
    /// MUF(D) for a 3000 km hop, MHz.
    public var muf: Double?
    /// Critical frequency of F2, MHz.
    public var foF2: Double?
    /// Sporadic E, MHz.
    public var foEs: Double?
    /// Height of F2, km.
    public var hmF2: Double?
    /// GIRO's confidence score (0…100), nil when the source gives none.
    public var confidence: Double?
}

public enum Ionosondes {
    public static let url = URL(string: "https://prop.kc2g.com/api/stations.json")!
    public static let credit = "KC2G · prop.kc2g.com · GIRO"
    /// Measures older than this are left out.
    public static let maxAge: TimeInterval = 2 * 3600
    /// Below this confidence a measure is left out (KC2G's own floor).
    public static let minConfidence = 25.0

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    /// The stations of stations.json measured since `now − maxAge`, with a
    /// confidence that is unknown or ≥ minConfidence; nil if it is not that
    /// file.
    public static func parse(_ data: Data, now: Date = Date()) -> [Ionosonde]? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        func number(_ v: Any?) -> Double? {
            if let n = v as? NSNumber { return n.doubleValue }
            if let s = v as? String { return Double(s) }
            return nil
        }
        var out: [Ionosonde] = []
        for e in list {
            guard let st = e["station"] as? [String: Any],
                  let lat = number(st["latitude"]), var lon = number(st["longitude"]),
                  let ts = e["time"] as? String, let time = timeFormat.date(from: String(ts.prefix(19))),
                  now.timeIntervalSince(time) <= maxAge else { continue }
            let cs = number(e["cs"]).flatMap { $0 < 0 ? nil : $0 }
            if let cs, cs < minConfidence { continue }
            if lon > 180 { lon -= 360 }
            let s = Ionosonde(name: (st["name"] as? String) ?? "", code: (st["code"] as? String) ?? "",
                              latitude: lat, longitude: lon, time: time,
                              muf: number(e["mufd"]), foF2: number(e["fof2"]), foEs: number(e["foes"]),
                              hmF2: number(e["hmf2"]), confidence: cs)
            guard s.muf != nil || s.foF2 != nil || s.foEs != nil else { continue }
            out.append(s)
        }
        return out
    }

    /// The station nearest to a place that has `value` (e.g. \.muf), with its
    /// distance in km. Two ionosondes at the same site (Rome has two): the
    /// one with a confidence score, then the latest, so the choice does not
    /// flip between them.
    public static func nearest(_ list: [Ionosonde], latitude: Double, longitude: Double,
                               having value: KeyPath<Ionosonde, Double?>) -> (station: Ionosonde, km: Double)? {
        let all = list.filter { $0[keyPath: value] != nil }
            .map { ($0, Maidenhead.distanceKm(latitude, longitude, $0.latitude, $0.longitude)) }
        guard let near = all.min(by: { $0.1 < $1.1 }) else { return nil }
        return all.filter { $0.1 - near.1 < 30 }.max { a, b in
            let ca = a.0.confidence != nil, cb = b.0.confidence != nil
            if ca != cb { return cb }
            return a.0.time < b.0.time
        }
    }

    /// HF amateur bands (m, lowest frequency in MHz) open for a 3000 km hop
    /// below `muf`, longest wavelength first.
    public static func bandsOpen(muf: Double) -> [Int] {
        [(80, 3.5), (60, 5.35), (40, 7.0), (30, 10.1), (20, 14.0), (17, 18.068), (15, 21.0), (12, 24.89), (10, 28.0)]
            .filter { $0.1 < muf }.map(\.0)
    }
}
