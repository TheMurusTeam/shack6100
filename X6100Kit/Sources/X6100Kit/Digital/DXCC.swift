#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import FT8Lib

/// The country (DXCC entity) of a callsign, from AD1C's cty.dat (the list
/// WSJT-X and the loggers use, embedded in FT8Lib). As the firmware's
/// dxcc.c: a whole call first ("=…" entries), then the longest prefix;
/// "/P", "/QRP" and the like are ignored, and in "EA8/DL1XYZ" the shorter
/// part says where the station is. Maritime and aeronautical mobiles have
/// no country.
public final class DXCC: Sendable {
    public struct Entity: Sendable, Equatable {
        /// As in cty.dat ("Fed. Rep. of Germany").
        public let name: String
        /// Shorter, for the list ("Germany").
        public let displayName: String
        /// Primary prefix ("DL").
        public let prefix: String
        /// "EU", "AS"…
        public let continent: String
        /// Centre of the entity (degrees, east positive).
        public let latitude: Double
        public let longitude: Double
        /// ISO 3166 code for the flag (nil: none).
        public let iso: String?

        /// The flag as an emoji (empty if none).
        public var flag: String { iso.map(DXCC.flag(iso:)) ?? "" }
    }

    /// The embedded list, read on first use (do it off the main thread).
    public static let shared: DXCC = {
        DXCC(cty: String(cString: x6100_cty_text()))
    }()

    private let entities: [Entity]
    private let exact: [String: Int]
    private let prefixes: [String: Int]
    private let longestPrefix: Int

    /// Parses a cty.dat text.
    public init(cty: String) {
        var entities: [Entity] = []
        var exact: [String: Int] = [:]
        var prefixes: [String: Int] = [:]
        var longest = 1

        // Records: 8 header fields ending with ':', then aliases up to ';'.
        var rest = Substring(cty)
        while let headerEnd = Self.nthColon(rest, 8) {
            let fields = rest[..<headerEnd].split(separator: ":", omittingEmptySubsequences: false)
                .map { $0.trimmingWhitespace() }
            rest = rest[rest.index(after: headerEnd)...]
            guard fields.count >= 8, let semi = rest.firstIndex(of: ";") else { break }
            let aliases = rest[..<semi]
            rest = rest[rest.index(after: semi)...]

            let name = fields[0]
            let primary = fields[7].hasPrefix("*") ? String(fields[7].dropFirst()) : fields[7]
            let lat = Double(fields[4]) ?? 0
            let lon = -(Double(fields[5]) ?? 0)          // cty.dat: west positive
            let index = entities.count
            entities.append(Entity(name: name, displayName: Self.shortNames[name] ?? name, prefix: primary,
                                   continent: fields[3], latitude: lat, longitude: lon,
                                   iso: DXCCFlags.iso[primary]))

            for raw in aliases.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == "\r" || $0 == " " || $0 == "\t" }) {
                // Overrides in brackets ((CQ) [ITU] <lat/lon> {cont} ~utc~) are left out.
                var alias = Substring(raw)
                if let cut = alias.firstIndex(where: { "([<{~".contains($0) }) { alias = alias[..<cut] }
                guard !alias.isEmpty else { continue }
                if alias.hasPrefix("=") {
                    exact[String(alias.dropFirst())] = index
                } else {
                    prefixes[String(alias)] = index
                    longest = max(longest, alias.count)
                }
            }
        }
        self.entities = entities
        self.exact = exact
        self.prefixes = prefixes
        self.longestPrefix = longest
    }

    public var count: Int { entities.count }

    /// The entity of a callsign, nil if unknown (or "<...>", /MM, /AM).
    public func lookup(_ call: String) -> Entity? {
        var c = call.uppercased()
        if c.hasPrefix("<"), c.hasSuffix(">") { c = String(c.dropFirst().dropLast()) }
        guard c.count >= 2, !c.contains("...") else { return nil }
        if let i = exact[c] { return entities[i] }

        var parts = c.split(separator: "/").map(String.init)
        if parts.contains(where: { $0 == "MM" || $0 == "AM" }) { return nil }
        parts.removeAll { Self.ignoredSuffixes.contains($0) || ($0.count == 1 && $0.first!.isNumber) }
        guard !parts.isEmpty else { return nil }
        let base: String
        if parts.count == 1 {
            base = parts[0]
            if let i = exact[base] { return entities[i] }
        } else {
            // The shorter part is where the station is.
            base = parts.min { $0.count < $1.count }!
        }
        var length = min(base.count, longestPrefix)
        while length > 0 {
            if let i = prefixes[String(base.prefix(length))] { return entities[i] }
            length -= 1
        }
        return nil
    }

    // MARK: Helpers

    private static let ignoredSuffixes: Set<String> = ["P", "M", "A", "B", "R", "T", "J", "QRP", "QRPP", "LH", "LGT", "AE", "AG", "KT"]

    /// As the firmware shows them.
    static let shortNames: [String: String] = [
        "Fed. Rep. of Germany": "Germany", "United States": "USA", "European Russia": "Russia",
        "Republic of Korea": "South Korea", "DPR of Korea": "North Korea", "United Arab Emirates": "UAE",
        "Slovak Republic": "Slovakia", "Czech Republic": "Czechia", "Bosnia-Herzegovina": "Bosnia",
        "Dem. Rep. of the Congo": "DR Congo", "Republic of the Congo": "Congo",
        "Republic of South Sudan": "South Sudan", "Antigua & Barbuda": "Antigua",
        "Trinidad & Tobago": "Trinidad", "Turks & Caicos Islands": "Turks & Caicos",
        "St. Kitts & Nevis": "St. Kitts", "Sov Mil Order of Malta": "SMOM", "UK Base Areas on Cyprus": "UK Cyprus",
    ]

    private static func nthColon(_ s: Substring, _ n: Int) -> Substring.Index? {
        var count = 0
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == ";" { return nil }      // malformed
            if s[i] == ":" {
                count += 1
                if count == n { return i }
            }
            i = s.index(after: i)
        }
        return nil
    }

    /// "IT" → 🇮🇹; "GB-ENG" → the flag of England.
    static func flag(iso: String) -> String {
        let up = iso.uppercased()
        if up.hasPrefix("GB-"), up.count == 6 {
            var s = String.UnicodeScalarView()
            s.append(Unicode.Scalar(0x1F3F4)!)
            for ch in ("gb" + up.dropFirst(3).lowercased()).unicodeScalars {
                s.append(Unicode.Scalar(0xE0000 + ch.value)!)
            }
            s.append(Unicode.Scalar(0xE007F)!)
            return String(s)
        }
        guard up.count == 2 else { return "" }
        var s = String.UnicodeScalarView()
        for ch in up.unicodeScalars {
            guard ch.value >= 65, ch.value <= 90 else { return "" }
            s.append(Unicode.Scalar(0x1F1E6 + ch.value - 65)!)
        }
        return String(s)
    }
}

/// Maidenhead locators: position and distance.
public enum Maidenhead {
    /// Centre of a 4- or 6-character locator (degrees, east positive).
    public static func coordinates(_ locator: String) -> (latitude: Double, longitude: Double)? {
        let c = Array(locator.uppercased().utf8)
        guard c.count == 4 || c.count >= 6,
              (65...82).contains(c[0]), (65...82).contains(c[1]),
              (48...57).contains(c[2]), (48...57).contains(c[3]) else { return nil }
        var lon = Double(c[0] - 65) * 20 + Double(c[2] - 48) * 2 - 180
        var lat = Double(c[1] - 65) * 10 + Double(c[3] - 48) - 90
        if c.count >= 6, (65...88).contains(c[4]), (65...88).contains(c[5]) {
            lon += Double(c[4] - 65) * (2.0 / 24) + 1.0 / 24
            lat += Double(c[5] - 65) * (1.0 / 24) + 0.5 / 24
        } else {
            lon += 1
            lat += 0.5
        }
        return (lat, lon)
    }

    /// Great-circle distance in km between two locators.
    public static func distanceKm(_ a: String, _ b: String) -> Int? {
        guard let p = coordinates(a), let q = coordinates(b) else { return nil }
        return Int(distanceKm(p.latitude, p.longitude, q.latitude, q.longitude).rounded())
    }

    public static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = Double.pi / 180
        let dlat = (lat2 - lat1) * r, dlon = (lon2 - lon1) * r
        let h = sin(dlat / 2) * sin(dlat / 2) + cos(lat1 * r) * cos(lat2 * r) * sin(dlon / 2) * sin(dlon / 2)
        return 2 * 6371 * asin(min(1, h.squareRoot()))
    }
}

extension Substring {
    func trimmingWhitespace() -> String {
        var s = self
        while let f = s.first, f == " " || f == "\t" || f == "\n" || f == "\r" { s.removeFirst() }
        while let l = s.last, l == " " || l == "\t" || l == "\n" || l == "\r" { s.removeLast() }
        return String(s)
    }
}
