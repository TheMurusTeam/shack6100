import Foundation

/// The Australian Bureau of Meteorology's global real-time foF2 map
/// (Space Weather Services, from ionosondes worldwide, every 15 minutes):
/// a 562 × 576 GIF, the plot −180…180° E, −90…90° N, foF2 in 12 colour
/// classes of 1 MHz (class n: n to n + 1 MHz). The app decodes the GIF to
/// RGB; this reads the classes out of the plot.
public struct IonosphereMap: Sendable {
    public static let url = URL(string: "https://www.sws.bom.gov.au/Images/HF%20Systems/Global%20HF/Ionospheric%20Map/WorldIMap0.gif")!
    public static let credit = "Australian Bureau of Meteorology · SWS"

    /// The plot in the GIF: the frame's lines (pixels) at ±180° and ±90°.
    static let imageSize = (width: 562, height: 576)
    static let west = 45, east = 514, north = 95, south = 529
    /// The legend's colours, class 1…12.
    static let palette: [(UInt8, UInt8, UInt8)] = [
        (255, 0, 0), (255, 255, 0), (128, 128, 0), (0, 128, 0), (0, 255, 0), (0, 255, 255),
        (0, 128, 128), (0, 0, 255), (0, 0, 128), (128, 0, 0), (128, 0, 128), (255, 0, 255),
    ]

    /// The plot's pixels inside the frame, row 0 at the north: the class
    /// (1…12), 0 for lines and text (coasts, grid).
    public let classes: [UInt8]
    public let width: Int
    public let height: Int

    /// From the GIF as RGB (3 bytes per pixel); nil if it is not that map.
    public init?(rgb: [UInt8], width w: Int, height h: Int) {
        guard w == Self.imageSize.width, h == Self.imageSize.height, rgb.count >= w * h * 3 else { return nil }
        let x0 = Self.west + 1, x1 = Self.east, y0 = Self.north + 1, y1 = Self.south
        width = x1 - x0
        height = y1 - y0
        var out = [UInt8](repeating: 0, count: width * height)
        var known = 0
        for y in 0 ..< height {
            for x in 0 ..< width {
                let i = ((y + y0) * w + (x + x0)) * 3
                let r = Int(rgb[i]), g = Int(rgb[i + 1]), b = Int(rgb[i + 2])
                // A little slack, for a decoder that does colour matching.
                if let k = Self.palette.firstIndex(where: {
                    abs(Int($0.0) - r) <= 24 && abs(Int($0.1) - g) <= 24 && abs(Int($0.2) - b) <= 24
                }) {
                    out[y * width + x] = UInt8(k + 1)
                    known += 1
                }
            }
        }
        // Mostly colours, or it is something else.
        guard known > width * height / 2 else { return nil }
        classes = out
    }

    /// The pixel of a place in `classes`.
    func pixel(latitude: Double, longitude: Double) -> (x: Int, y: Int) {
        let fx = (longitude + 180) / 360 * Double(Self.east - Self.west) - 1
        let fy = (90 - latitude) / 180 * Double(Self.south - Self.north) - 1
        return (min(max(Int(fx.rounded()), 0), width - 1), min(max(Int(fy.rounded()), 0), height - 1))
    }

    /// foF2's class at a place (n: n to n + 1 MHz), from the nearest
    /// coloured pixel (a coast or grid line may be on it); nil if none.
    public func foF2Class(latitude: Double, longitude: Double) -> Int? {
        let p = pixel(latitude: latitude, longitude: longitude)
        for r in 0 ... 4 {
            for dy in -r ... r {
                for dx in -r ... r where max(abs(dx), abs(dy)) == r {
                    let x = p.x + dx, y = p.y + dy
                    guard x >= 0, x < width, y >= 0, y < height else { continue }
                    let k = classes[y * width + x]
                    if k > 0 { return Int(k) }
                }
            }
        }
        return nil
    }

    /// Amateur bands below a foF2 for NVIS (near-vertical, 0–400 km),
    /// longest wavelength first.
    public static func nvisBands(foF2: Double) -> [Int] {
        [(160, 1.81), (80, 3.5), (60, 5.35), (40, 7.0), (30, 10.1)].filter { $0.1 < foF2 }.map(\.0)
    }
}
