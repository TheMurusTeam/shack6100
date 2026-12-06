import Foundation

/// Natural Earth's 1:110m land (public domain): closed rings in degrees
/// (x longitude, y latitude), read once from the app's ne_110m_land.txt.
/// The apps draw them.
public enum WorldLand {
    public static let rings: [[CGPoint]] = {
        guard let url = Bundle.main.url(forResource: "ne_110m_land", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }()

    /// One ring per line, "lon,lat lon,lat …"; lines starting with # skipped.
    public static func parse(_ text: String) -> [[CGPoint]] {
        var rings: [[CGPoint]] = []
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            var ring: [CGPoint] = []
            for pair in line.split(separator: " ") {
                let c = pair.split(separator: ",")
                guard c.count == 2, let x = Double(c[0]), let y = Double(c[1]) else { continue }
                ring.append(CGPoint(x: x, y: y))
            }
            if !ring.isEmpty { rings.append(ring) }
        }
        return rings
    }
}
