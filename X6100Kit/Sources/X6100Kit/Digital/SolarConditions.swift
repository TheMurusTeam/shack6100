import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// HF band conditions as N0NBH computes them (www.hamqsl.com, Paul L
/// Herrman N0NBH), from the solar data: four groups of bands, day and
/// night, "Good", "Fair" or "Poor". The same for everyone: the app picks
/// the day or night column from the sun at the station's locator.
public struct SolarConditions: Sendable, Equatable {
    public enum Rating: String, Sendable {
        case good = "Good", fair = "Fair", poor = "Poor"
    }

    public struct Group: Sendable, Equatable {
        /// "80m-40m".
        public var name: String
        public var day: Rating?
        public var night: Rating?
    }

    public static let url = URL(string: "https://www.hamqsl.com/solarxml.php")!
    public static let credit = "N0NBH · hamqsl.com"

    /// In the feed's order: 80m-40m, 30m-20m, 17m-15m, 12m-10m.
    public var groups: [Group] = []
    /// "27 Nov 2026 0146 GMT".
    public var updated = ""
    public var solarFlux = ""
    public var kIndex = ""
    public var aIndex = ""
    public var sunspots = ""
    /// "QUIET", "UNSETTLED", "ACTIVE", "STORM"…
    public var geomagField = ""
    /// "S1-S2".
    public var signalNoise = ""

    public init() {}

    /// The XML of solarxml.php, or nil when it has no band conditions.
    public static func parse(_ data: Data) -> SolarConditions? {
        let p = Parser()
        let x = XMLParser(data: data)
        x.delegate = p
        guard x.parse(), !p.result.groups.isEmpty else { return nil }
        return p.result
    }

    private final class Parser: NSObject, XMLParserDelegate {
        var result = SolarConditions()
        private var text = ""
        private var band: (name: String, time: String)?
        private var inHF = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            if name == "calculatedconditions" { inHF = true }
            if name == "band", inHF { band = (attributes["name"] ?? "", attributes["time"] ?? "") }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "calculatedconditions": inHF = false
            case "band":
                guard let b = band, !b.name.isEmpty else { break }
                let rating = Rating(rawValue: value.capitalized)
                var i = result.groups.firstIndex { $0.name == b.name }
                if i == nil {
                    result.groups.append(Group(name: b.name))
                    i = result.groups.count - 1
                }
                if b.time.lowercased() == "night" { result.groups[i!].night = rating } else { result.groups[i!].day = rating }
                band = nil
            case "updated": result.updated = value
            case "solarflux": result.solarFlux = value
            case "kindex": result.kIndex = value
            case "aindex": result.aIndex = value
            case "sunspots": result.sunspots = value
            case "geomagfield": result.geomagField = value
            case "signalnoise": result.signalNoise = value
            default: break
            }
            text = ""
        }
    }
}

/// Where the sun is: enough to tell day from night at a place (NOAA's
/// approximate formulas, within a few minutes).
public enum Sun {
    /// Elevation in degrees above the horizon at `date`, latitude and
    /// longitude in degrees (east positive).
    public static func elevation(at date: Date, latitude: Double, longitude: Double) -> Double {
        let jd = date.timeIntervalSince1970 / 86400 + 2_440_587.5
        let n = jd - 2_451_545.0
        let rad = Double.pi / 180
        // Mean longitude and anomaly, ecliptic longitude.
        let L = (280.460 + 0.9856474 * n).truncatingRemainder(dividingBy: 360)
        let g = (357.528 + 0.9856003 * n).truncatingRemainder(dividingBy: 360) * rad
        let lambda = (L + 1.915 * sin(g) + 0.020 * sin(2 * g)) * rad
        let epsilon = (23.439 - 0.0000004 * n) * rad
        let declination = asin(sin(epsilon) * sin(lambda))
        let ra = atan2(cos(epsilon) * sin(lambda), cos(lambda))
        // Greenwich mean sidereal time, local hour angle.
        let gmst = (280.46061837 + 360.98564736629 * n).truncatingRemainder(dividingBy: 360)
        let hourAngle = (gmst + longitude) * rad - ra
        let lat = latitude * rad
        let sinAlt = sin(lat) * sin(declination) + cos(lat) * cos(declination) * cos(hourAngle)
        return asin(max(-1, min(1, sinAlt))) / rad
    }

    /// Day when the sun is above the horizon.
    public static func isDay(at date: Date, latitude: Double, longitude: Double) -> Bool {
        elevation(at: date, latitude: latitude, longitude: longitude) > 0
    }

    /// The next sunrise or sunset after `date` (to the minute), within two
    /// days; nil where the sun does not rise or set (polar day or night).
    public static func nextChange(after date: Date, latitude: Double, longitude: Double) -> Date? {
        let day = isDay(at: date, latitude: latitude, longitude: longitude)
        var t = date
        let limit = date.addingTimeInterval(2 * 86400)
        // Ten-minute steps, then the minute.
        while t < limit {
            let next = t.addingTimeInterval(600)
            if isDay(at: next, latitude: latitude, longitude: longitude) != day {
                var a = t
                while a < next {
                    a = a.addingTimeInterval(60)
                    if isDay(at: a, latitude: latitude, longitude: longitude) != day { return a }
                }
                return next
            }
            t = next
        }
        return nil
    }
}
