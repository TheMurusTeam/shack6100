import Foundation

/// NOAA SWPC's public space weather data (services.swpc.noaa.gov): the
/// planetary Kp (3-hourly, 7 days), GOES X-ray flux (0.1–0.8 nm, 6 hours),
/// the NOAA scales now (R radio blackouts, S radiation, G geomagnetic),
/// the 10.7 cm flux and the solar wind at L1.
public enum SpaceWeather {
    public static let credit = "NOAA SWPC"
    static let base = "https://services.swpc.noaa.gov/"
    public static let kpURL = URL(string: base + "products/noaa-planetary-k-index.json")!
    public static let xrayURL = URL(string: base + "json/goes/primary/xrays-6-hour.json")!
    public static let scalesURL = URL(string: base + "products/noaa-scales.json")!
    public static let fluxURL = URL(string: base + "products/summary/10cm-flux.json")!
    public static let windSpeedURL = URL(string: base + "products/summary/solar-wind-speed.json")!
    public static let windFieldURL = URL(string: base + "products/summary/solar-wind-mag-field.json")!

    public struct Sample: Sendable, Equatable {
        public var time: Date
        public var value: Double
    }

    /// The NOAA scales now (0…5 each).
    public struct Scales: Sendable, Equatable {
        public var r = 0, s = 0, g = 0
    }

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    static func date(_ v: Any?) -> Date? {
        (v as? String).flatMap { time.date(from: String($0.replacingOccurrences(of: " ", with: "T").prefix(19))) }
    }

    static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private static func objects(_ data: Data) -> [[String: Any]]? {
        try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    }

    /// noaa-planetary-k-index.json: Kp every 3 hours, oldest first.
    public static func parseKp(_ data: Data) -> [Sample]? {
        objects(data)?.compactMap { e in
            guard let t = date(e["time_tag"]), let v = number(e["Kp"]) else { return nil }
            return Sample(time: t, value: v)
        }
    }

    /// xrays-*.json: the long channel (0.1–0.8 nm, the one flares are
    /// classed by), W/m², oldest first.
    public static func parseXray(_ data: Data) -> [Sample]? {
        objects(data)?.compactMap { e in
            guard (e["energy"] as? String) == "0.1-0.8nm", let t = date(e["time_tag"]),
                  let v = number(e["flux"]), v > 0 else { return nil }
            return Sample(time: t, value: v)
        }
    }

    /// noaa-scales.json: the scales observed now ("0").
    public static func parseScales(_ data: Data) -> Scales? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let now = root["0"] as? [String: Any] else { return nil }
        func scale(_ k: String) -> Int { number((now[k] as? [String: Any])?["Scale"]).map { Int($0) } ?? 0 }
        return Scales(r: scale("R"), s: scale("S"), g: scale("G"))
    }

    /// A one-object summary (10cm-flux, solar-wind-speed, …): `key`'s value.
    public static func parseSummary(_ data: Data, key: String) -> Double? {
        objects(data)?.first.flatMap { number($0[key]) }
    }

    public static let drapURL = URL(string: base + "text/drap_global_frequencies.txt")!

    /// D-RAP (D-region absorption): per point of a world grid (4° × 2°),
    /// the highest frequency with 1 dB of absorption on a vertical path, MHz
    /// (0: none); from flares on the day side, protons over the poles.
    public struct Absorption: Sendable, Equatable {
        public var latitudes: [Double]
        public var longitudes: [Double]
        /// values[row][column], rows as latitudes (north first).
        public var values: [[Double]]
        /// "Normal X-ray Background", "Normal Proton Background", …
        public var xrayMessage = ""
        public var protonMessage = ""

        /// At the grid point nearest to a place.
        public func value(latitude: Double, longitude: Double) -> Double? {
            guard let r = latitudes.indices.min(by: { abs(latitudes[$0] - latitude) < abs(latitudes[$1] - latitude) }),
                  let c = longitudes.indices.min(by: { abs(longitudes[$0] - longitude) < abs(longitudes[$1] - longitude) }),
                  values.indices.contains(r), values[r].indices.contains(c) else { return nil }
            return values[r][c]
        }

        public var maximum: Double { values.joined().max() ?? 0 }
    }

    /// drap_global_frequencies.txt.
    public static func parseAbsorption(_ data: Data) -> Absorption? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var lons: [Double] = [], lats: [Double] = [], rows: [[Double]] = []
        var xray = "", proton = ""
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            if line.hasPrefix("#") {
                let parts = line.dropFirst().split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespaces), val = parts[1].trimmingCharacters(in: .whitespaces)
                if key == "X-RAY Message" { xray = val }
                if key == "Proton Message" { proton = val }
                continue
            }
            if line.contains("|") {
                let p = line.split(separator: "|", maxSplits: 1)
                guard p.count == 2, let lat = Double(p[0].trimmingCharacters(in: .whitespaces)) else { continue }
                let v = p[1].split(separator: " ").compactMap { Double($0) }
                lats.append(lat)
                rows.append(v)
            } else if lons.isEmpty, !line.hasPrefix("-") {
                let v = line.split(separator: " ").compactMap { Double($0) }
                if v.count >= 2 { lons = v }
            }
        }
        guard !lons.isEmpty, !rows.isEmpty, rows.allSatisfy({ $0.count == lons.count }) else { return nil }
        return Absorption(latitudes: lats, longitudes: lons, values: rows, xrayMessage: xray, protonMessage: proton)
    }

    /// The flare class of an X-ray flux: "C2.2", "M1.0", "X3.1".
    public static func flareClass(_ flux: Double) -> String {
        let classes: [(String, Double)] = [("X", 1e-4), ("M", 1e-5), ("C", 1e-6), ("B", 1e-7), ("A", 1e-8)]
        for (l, b) in classes where flux >= b {
            return String(format: "%@%.1f", l, flux / b)
        }
        return String(format: "A%.1f", flux / 1e-8)
    }
}
