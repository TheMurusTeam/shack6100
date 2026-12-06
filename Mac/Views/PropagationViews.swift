import AppKit
import ShackCore
import X6100Kit

// MARK: - World map

/// The land as a path in degrees (WorldLand.rings, ShackCore), and the
/// map drawing.
extension WorldLand {
    static let path: CGPath = {
        let p = CGMutablePath()
        for ring in rings where !ring.isEmpty {
            p.move(to: ring[0])
            for pt in ring.dropFirst() { p.addLine(to: pt) }
            p.closeSubpath()
        }
        return p
    }()

    /// Draws land, night shading and the grid into `rect`
    /// (equirectangular, longitudes −180…180, latitudes `lat`).
    @MainActor
    static func draw(in rect: NSRect, lat: ClosedRange<Double>, now: Date,
                     ocean: NSColor, land: NSColor, coast: NSColor) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.clip()
        ocean.setFill()
        rect.fill()
        // degrees → points
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width / 360, y: rect.height / (lat.upperBound - lat.lowerBound))
        ctx.translateBy(x: 180, y: -lat.lowerBound)
        ctx.addPath(path)
        ctx.setFillColor(land.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path.copy(using: [transform(rect, lat: lat)]) ?? path)
        ctx.setStrokeColor(coast.cgColor)
        ctx.setLineWidth(0.5)
        ctx.strokePath()
        drawNight(in: rect, lat: lat, now: now)
        ctx.restoreGState()
    }

    /// Night over a map: darker as the sun goes down (to −12°).
    @MainActor
    static func drawNight(in rect: NSRect, lat: ClosedRange<Double>, now: Date) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cell: CGFloat = 3
        var y = rect.minY
        while y < rect.maxY {
            var x = rect.minX
            let la = lat.lowerBound + Double((y + cell / 2 - rect.minY) / rect.height) * (lat.upperBound - lat.lowerBound)
            while x < rect.maxX {
                let lo = -180 + Double((x + cell / 2 - rect.minX) / rect.width) * 360
                let e = Sun.elevation(at: now, latitude: la, longitude: lo)
                if e < 0 {
                    ctx.setFillColor(NSColor(calibratedWhite: 0, alpha: CGFloat(min(-e / 12, 1)) * 0.45).cgColor)
                    ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
                }
                x += cell
            }
            y += cell
        }
    }

    static func transform(_ rect: NSRect, lat: ClosedRange<Double>) -> CGAffineTransform {
        CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / 360, y: rect.height / (lat.upperBound - lat.lowerBound))
            .translatedBy(x: 180, y: -lat.lowerBound)
    }

    static func point(_ latitude: Double, _ longitude: Double, in rect: NSRect, lat: ClosedRange<Double>) -> NSPoint {
        NSPoint(x: rect.minX + CGFloat((longitude + 180) / 360) * rect.width,
                y: rect.minY + CGFloat((latitude - lat.lowerBound) / (lat.upperBound - lat.lowerBound)) * rect.height)
    }
}

// MARK: - MUF tab

/// PHONE's MUF tab: on the left the world with the ionosondes coloured by
/// their MUF(3000 km) (KC2G's data), night shaded, the station marked; on
/// the right the nearest station's numbers and the bands open to 3000 km.
final class MUFMapView: NSView {
    var stations: [Ionosonde] = [] { didSet { needsDisplay = true } }
    var error: String? { didSet { needsDisplay = true } }
    /// The station's locator; empty: no position, no nearest.
    var locator = "" { didSet { if locator != oldValue { needsDisplay = true } } }

    @IBInspectable var titleColor: NSColor = .secondaryLabelColor
    @IBInspectable var textColor: NSColor = .labelColor
    @IBInspectable var oceanColor: NSColor = NSColor(srgbRed: 0.05, green: 0.10, blue: 0.17, alpha: 1)
    @IBInspectable var landColor: NSColor = NSColor(srgbRed: 0.20, green: 0.24, blue: 0.29, alpha: 1)
    @IBInspectable var coastColor: NSColor = NSColor(srgbRed: 0.35, green: 0.40, blue: 0.47, alpha: 1)

    /// The latitudes shown (no Antarctica, little Arctic).
    static let latitudes = -60.0 ... 80.0

    /// MUF colour, by the highest band it opens.
    static func color(_ muf: Double) -> NSColor {
        switch muf {
        case 28...: return NSColor(srgbRed: 0.95, green: 0.25, blue: 0.30, alpha: 1)
        case 21...: return NSColor(srgbRed: 1.00, green: 0.55, blue: 0.20, alpha: 1)
        case 14...: return NSColor(srgbRed: 1.00, green: 0.85, blue: 0.25, alpha: 1)
        case 10...: return NSColor(srgbRed: 0.35, green: 0.85, blue: 0.40, alpha: 1)
        case 7...: return NSColor(srgbRed: 0.30, green: 0.75, blue: 0.95, alpha: 1)
        default: return NSColor(srgbRed: 0.45, green: 0.45, blue: 0.95, alpha: 1)
        }
    }

    private static let legend: [(String, Double)] = [("<7", 5), ("7", 7), ("10", 10), ("14", 14), ("21", 21), ("28+", 28)]

    private func draw(_ s: String, at p: NSPoint, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        (s as NSString).draw(at: p, withAttributes: a)
    }

    override func draw(_ dirtyRect: NSRect) {
        let now = Date()
        let lat = Self.latitudes
        let h = bounds.height - 8
        let map = NSRect(x: 4, y: 4, width: (h * 360 / (lat.upperBound - lat.lowerBound)).rounded(), height: h)
        WorldLand.draw(in: map, lat: lat, now: now, ocean: oceanColor, land: landColor, coast: coastColor)

        let me = locator.isEmpty ? nil : Maidenhead.coordinates(locator)
        let nearest = me.flatMap { Ionosondes.nearest(stations, latitude: $0.latitude, longitude: $0.longitude, having: \.muf) }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: map, xRadius: 6, yRadius: 6).addClip()
        for s in stations {
            guard let muf = s.muf, lat.contains(s.latitude) else { continue }
            let p = WorldLand.point(s.latitude, s.longitude, in: map, lat: lat)
            let r: CGFloat = 3.5
            let dot = NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            Self.color(muf).setFill()
            dot.fill()
            NSColor.black.withAlphaComponent(0.7).setStroke()
            dot.lineWidth = 0.75
            dot.stroke()
        }
        if let n = nearest {
            let p = WorldLand.point(n.station.latitude, n.station.longitude, in: map, lat: lat)
            let ring = NSBezierPath(ovalIn: NSRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
            NSColor.white.setStroke()
            ring.lineWidth = 1.25
            ring.stroke()
        }
        if let me {
            // The station: a small white cross.
            let p = WorldLand.point(me.latitude, me.longitude, in: map, lat: lat)
            let c = NSBezierPath()
            c.move(to: NSPoint(x: p.x - 4, y: p.y)); c.line(to: NSPoint(x: p.x + 4, y: p.y))
            c.move(to: NSPoint(x: p.x, y: p.y - 4)); c.line(to: NSPoint(x: p.x, y: p.y + 4))
            c.lineWidth = 1.5
            NSColor.white.setStroke()
            c.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Right column, from the top.
        let x = map.maxX + 16
        var y = bounds.height - 18
        func line(_ s: String, size: CGFloat = 11, weight: NSFont.Weight = .regular, color: NSColor? = nil) {
            draw(s, at: NSPoint(x: x, y: y), size: size, weight: weight, color: color ?? textColor)
            y -= 15
        }
        if stations.isEmpty {
            line(error.map { "Ionosonde data not available: \($0)" } ?? "Loading ionosonde data…", color: titleColor)
        } else if me == nil {
            line("Locator not set on the radio", color: titleColor)
        } else if let n = nearest, let muf = n.station.muf {
            // "18.4 MHz  MUF 3000 km", large then small.
            y -= 8
            let big = String(format: "%.1f MHz", muf)
            let bigFont = NSFont.systemFont(ofSize: 18, weight: .bold)
            draw(big, at: NSPoint(x: x, y: y), size: 18, weight: .bold, color: Self.color(muf))
            let bw = (big as NSString).size(withAttributes: [.font: bigFont]).width
            draw("MUF 3000 km", at: NSPoint(x: x + bw + 8, y: y + 3), size: 10, weight: .semibold, color: titleColor)
            y -= 18
            let age = max(Int(now.timeIntervalSince(n.station.time) / 60), 0)
            line("\(n.station.name) · \(Int(n.km.rounded())) km · \(age) min ago")
            var f: [String] = []
            if let v = n.station.foF2 { f.append(String(format: "foF2 %.2f MHz", v)) }
            if let v = n.station.hmF2 { f.append(String(format: "hmF2 %.0f km", v)) }
            if !f.isEmpty { line(f.joined(separator: " · ")) }
            if let me, let es = Ionosondes.nearest(stations, latitude: me.latitude, longitude: me.longitude, having: \.foEs),
               es.km < 1500, let v = es.station.foEs {
                line(String(format: "Es: foEs %.1f MHz at ", v) + "\(es.station.name) (\(Int(es.km.rounded())) km)")
            }
            let open = Ionosondes.bandsOpen(muf: muf)
            line(open.isEmpty ? "No band open to 3000 km" : "Open to 3000 km: " + open.map { "\($0)" }.joined(separator: " ") + " m")
        }

        // Legend and credit, at the bottom.
        var lx = x
        for (label, v) in Self.legend {
            Self.color(v).setFill()
            NSBezierPath(roundedRect: NSRect(x: lx, y: 20, width: 10, height: 10), xRadius: 2, yRadius: 2).fill()
            draw(label, at: NSPoint(x: lx + 13, y: 18), size: 10, color: titleColor)
            lx += 13 + ((label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10)]).width) + 10
        }
        draw("MHz", at: NSPoint(x: lx, y: 18), size: 10, color: titleColor)
        draw(Ionosondes.credit, at: NSPoint(x: x, y: 4), size: 9, color: titleColor)
    }
}

// MARK: - Ionosphere tab

/// PHONE's Ionosphere tab: on the left the BoM's foF2 map (recoloured,
/// night shaded, the station marked), on the right foF2 at the station
/// and the bands for NVIS.
final class IonosphereMapView: NSView {
    /// The map, recoloured (see color), row 0 north: made again when the
    /// map is set.
    private(set) var image: CGImage?
    var map: IonosphereMap? { didSet { image = map.flatMap(Self.render); needsDisplay = true } }
    var made: Date? { didSet { needsDisplay = true } }
    var error: String? { didSet { needsDisplay = true } }
    var locator = "" { didSet { if locator != oldValue { needsDisplay = true } } }

    @IBInspectable var titleColor: NSColor = .secondaryLabelColor
    @IBInspectable var textColor: NSColor = .labelColor
    @IBInspectable var backColor: NSColor = NSColor(srgbRed: 0.05, green: 0.10, blue: 0.17, alpha: 1)

    /// foF2 class n (n to n + 1 MHz): blue (low) to red (high).
    static func color(_ n: Int) -> NSColor {
        let t = CGFloat(min(max(n, 1), 12) - 1) / 11
        return NSColor(calibratedHue: 0.68 * (1 - t), saturation: 0.75, brightness: 0.92, alpha: 1)
    }

    /// The classes in their colours (0, coasts and grid: dark, see-through).
    private static func render(_ m: IonosphereMap) -> CGImage? {
        var px = [UInt8](repeating: 0, count: m.width * m.height * 4)
        let colors = (1 ... 12).map { color($0).usingColorSpace(.sRGB) ?? .gray }
        for i in 0 ..< m.width * m.height {
            let k = Int(m.classes[i])
            if k == 0 {                          // coasts and grid: dark, see-through
                px[i * 4 + 3] = 150
                continue
            }
            let c = colors[k - 1]
            px[i * 4] = UInt8(c.redComponent * 255)
            px[i * 4 + 1] = UInt8(c.greenComponent * 255)
            px[i * 4 + 2] = UInt8(c.blueComponent * 255)
            px[i * 4 + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: m.width, height: m.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: m.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm"
        return f
    }()

    private func draw(_ s: String, at p: NSPoint, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        (s as NSString).draw(at: p, withAttributes: a)
    }

    override func draw(_ dirtyRect: NSRect) {
        let now = Date()
        let lat = MUFMapView.latitudes
        let h = bounds.height - 8
        let rect = NSRect(x: 4, y: 4, width: (h * 360 / (lat.upperBound - lat.lowerBound)).rounded(), height: h)
        let me = locator.isEmpty ? nil : Maidenhead.coordinates(locator)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
        backColor.setFill()
        rect.fill()
        if let image, let ctx = NSGraphicsContext.current?.cgContext {
            // The rows of the latitudes shown (the image: 90° N at row 0).
            let ih = CGFloat(image.height)
            let top = ((90 - lat.upperBound) / 180) * ih, bottom = ((90 - lat.lowerBound) / 180) * ih
            if let part = image.cropping(to: CGRect(x: 0, y: top, width: CGFloat(image.width), height: bottom - top)) {
                ctx.interpolationQuality = .medium
                ctx.draw(part, in: rect)
            }
            WorldLand.drawNight(in: rect, lat: lat, now: now)
        }
        if let me {
            let p = WorldLand.point(me.latitude, me.longitude, in: rect, lat: lat)
            let c = NSBezierPath()
            c.move(to: NSPoint(x: p.x - 4, y: p.y)); c.line(to: NSPoint(x: p.x + 4, y: p.y))
            c.move(to: NSPoint(x: p.x, y: p.y - 4)); c.line(to: NSPoint(x: p.x, y: p.y + 4))
            c.lineWidth = 1.5
            NSColor.white.setStroke()
            c.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Right column.
        let x = rect.maxX + 16
        var y = bounds.height - 18
        func line(_ s: String, size: CGFloat = 11, weight: NSFont.Weight = .regular, color: NSColor? = nil) {
            draw(s, at: NSPoint(x: x, y: y), size: size, weight: weight, color: color ?? textColor)
            y -= 15
        }
        if map == nil {
            line(error.map { "Ionospheric map not available: \($0)" } ?? "Loading the ionospheric map…", color: titleColor)
        } else if me == nil {
            line("Locator not set on the radio", color: titleColor)
        } else if let me, let k = map?.foF2Class(latitude: me.latitude, longitude: me.longitude) {
            y -= 8
            let big = "foF2 \(k)–\(k + 1) MHz"
            let bigFont = NSFont.systemFont(ofSize: 18, weight: .bold)
            draw(big, at: NSPoint(x: x, y: y), size: 18, weight: .bold, color: Self.color(k))
            let bw = (big as NSString).size(withAttributes: [.font: bigFont]).width
            draw("at \(locator.prefix(4).uppercased())", at: NSPoint(x: x + bw + 8, y: y + 3), size: 10,
                 weight: .semibold, color: titleColor)
            y -= 18
            let nvis = IonosphereMap.nvisBands(foF2: Double(k))
            line(nvis.isEmpty ? "No band for NVIS (0–400 km)" : "NVIS (0–400 km): " + nvis.map { "\($0)" }.joined(separator: " ") + " m")
            line("Critical frequency of the F2 layer:")
            line("vertical signals below it come back", color: titleColor)
        }
        if let made, map != nil { line("Map of \(Self.time.string(from: made)) UTC", color: titleColor) }

        // Legend and credit.
        var lx = x
        for n in 1 ... 12 {
            Self.color(n).setFill()
            NSRect(x: lx, y: 20, width: 14, height: 10).fill()
            if n % 2 == 1 { draw("\(n)", at: NSPoint(x: lx + 1, y: 31), size: 9, color: titleColor) }
            lx += 14
        }
        draw("MHz", at: NSPoint(x: lx + 4, y: 18), size: 10, color: titleColor)
        draw(IonosphereMap.credit, at: NSPoint(x: x, y: 4), size: 9, color: titleColor)
    }
}

// MARK: - Space weather tab

/// PHONE's Space Wx tab: Kp over 7 days (bars, NOAA's colours), the X-ray
/// flux over 6 hours (log, flare classes), and on the right the NOAA
/// scales now, the flare class, SFI and the solar wind.
final class SpaceWeatherView: NSView {
    var kp: [SpaceWeather.Sample] = [] { didSet { needsDisplay = true } }
    var xray: [SpaceWeather.Sample] = [] { didSet { needsDisplay = true } }
    var scales: SpaceWeather.Scales? { didSet { needsDisplay = true } }
    var flux: Double? { didSet { needsDisplay = true } }
    var windSpeed: Double? { didSet { needsDisplay = true } }
    var bz: Double? { didSet { needsDisplay = true } }
    var absorption: SpaceWeather.Absorption? { didSet { needsDisplay = true } }
    /// The station's locator, for the absorption here.
    var locator = "" { didSet { if locator != oldValue { needsDisplay = true } } }
    var error: String? { didSet { needsDisplay = true } }

    @IBInspectable var titleColor: NSColor = .secondaryLabelColor
    @IBInspectable var textColor: NSColor = .labelColor
    @IBInspectable var plotColor: NSColor = NSColor(srgbRed: 0.05, green: 0.10, blue: 0.17, alpha: 1)
    @IBInspectable var gridColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.12)

    static let quiet = NSColor(srgbRed: 0.35, green: 0.80, blue: 0.40, alpha: 1)
    static let unsettled = NSColor(srgbRed: 1.00, green: 0.80, blue: 0.25, alpha: 1)
    static let storm = NSColor(srgbRed: 0.95, green: 0.30, blue: 0.30, alpha: 1)

    static func kpColor(_ kp: Double) -> NSColor { kp >= 5 ? storm : kp >= 4 ? unsettled : quiet }
    static func scaleColor(_ n: Int) -> NSColor { n >= 3 ? storm : n >= 1 ? unsettled : quiet }

    private func draw(_ s: String, at p: NSPoint, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor, right: Bool = false, centered: Bool = false) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        let t = s as NSString
        let w = t.size(withAttributes: a).width
        t.draw(at: NSPoint(x: right ? p.x - w : centered ? p.x - w / 2 : p.x, y: p.y), withAttributes: a)
    }

    private func plot(_ r: NSRect) {
        plotColor.setFill()
        NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        let h = bounds.height
        let chartTop = h - 18, chartBottom: CGFloat = 16
        if kp.isEmpty, xray.isEmpty, scales == nil {
            draw(error.map { "Space weather not available: \($0)" } ?? "Loading space weather…",
                 at: NSPoint(x: 8, y: h - 20), size: 11, color: titleColor)
            return
        }

        // Kp, 7 days.
        let kr = NSRect(x: 4, y: chartBottom, width: 250, height: chartTop - chartBottom)
        draw("Kp · 7 days", at: NSPoint(x: kr.minX + 2, y: chartTop + 2), size: 10, weight: .semibold, color: titleColor)
        plot(kr)
        let inner = kr.insetBy(dx: 4, dy: 4)
        for level in [3.0, 6.0] {
            let y = inner.minY + inner.height * CGFloat(level / 9)
            gridColor.setFill()
            NSRect(x: inner.minX, y: y, width: inner.width, height: 0.5).fill()
            draw("\(Int(level))", at: NSPoint(x: inner.minX + 1, y: y + 1), size: 8, color: titleColor)
        }
        if let last = kp.last?.time {
            let span: TimeInterval = 7 * 86400, start = last.addingTimeInterval(-span + 3 * 3600)
            let barW = inner.width / 56
            for s in kp where s.time >= start {
                let x = inner.minX + CGFloat(s.time.timeIntervalSince(start) / (3 * 3600)) * barW
                let bh = max(inner.height * CGFloat(min(s.value, 9) / 9), 1)
                Self.kpColor(s.value).setFill()
                NSRect(x: x + 0.5, y: inner.minY, width: max(barW - 1, 1), height: bh).fill()
            }
            // Days under the plot.
            let f = DateFormatter()
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "d"
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "UTC")!
            var day = cal.startOfDay(for: start)
            while day <= last {
                if day >= start {
                    let x = inner.minX + CGFloat(day.timeIntervalSince(start) / (3 * 3600)) * barW
                    draw(f.string(from: day), at: NSPoint(x: x, y: 2), size: 9, color: titleColor, centered: true)
                }
                day = day.addingTimeInterval(86400)
            }
        }

        // X-ray, 6 hours, log 1e-8…1e-3.
        let xr = NSRect(x: kr.maxX + 12, y: chartBottom, width: 200, height: chartTop - chartBottom)
        draw("X-rays · 6 hours", at: NSPoint(x: xr.minX + 2, y: chartTop + 2), size: 10, weight: .semibold, color: titleColor)
        plot(xr)
        let xi = xr.insetBy(dx: 4, dy: 4)
        func yOf(_ v: Double) -> CGFloat {
            xi.minY + xi.height * CGFloat((log10(max(v, 1e-9)) + 8) / 5)
        }
        for (i, l) in ["A", "B", "C", "M", "X"].enumerated() {
            let y = xi.minY + xi.height * CGFloat(i) / 5
            if i > 0 {
                gridColor.setFill()
                NSRect(x: xi.minX, y: y, width: xi.width, height: 0.5).fill()
            }
            draw(l, at: NSPoint(x: xi.maxX - 1, y: y + 1), size: 8, weight: .semibold, color: titleColor, right: true)
        }
        if let last = xray.last?.time {
            let span: TimeInterval = 6 * 3600, start = last.addingTimeInterval(-span)
            let path = NSBezierPath()
            var started = false
            for s in xray where s.time >= start {
                let p = NSPoint(x: xi.minX + CGFloat(s.time.timeIntervalSince(start) / span) * xi.width,
                                y: min(max(yOf(s.value), xi.minY), xi.maxY))
                if started { path.line(to: p) } else { path.move(to: p); started = true }
            }
            path.lineWidth = 1.25
            NSColor(srgbRed: 1.0, green: 0.65, blue: 0.25, alpha: 1).setStroke()
            path.stroke()
            draw("−6 h", at: NSPoint(x: xi.minX, y: 2), size: 9, color: titleColor)
            draw("now", at: NSPoint(x: xi.maxX, y: 2), size: 9, color: titleColor, right: true)
        }

        // Right column.
        let x = xr.maxX + 14
        var y = h - 26
        if let sc = scales {
            var bx = x
            for (name, n) in [("R", sc.r), ("S", sc.s), ("G", sc.g)] {
                let label = "\(name)\(n)"
                let r = NSRect(x: bx, y: y - 2, width: 34, height: 20)
                Self.scaleColor(n).withAlphaComponent(0.85).setFill()
                NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
                draw(label, at: NSPoint(x: r.midX, y: r.minY + 2), size: 13, weight: .bold, color: .black, centered: true)
                bx += 40
            }
            y -= 22
            let what = sc.r >= 1 ? "Radio blackout (day side)"
                : sc.g >= 1 ? "Geomagnetic storm"
                : (kp.last?.value ?? 0) >= 4 ? "Unsettled field" : "Quiet"
            draw(what, at: NSPoint(x: x, y: y), size: 11, weight: .semibold, color: textColor)
            y -= 16
        }
        var parts: [String] = []
        if let k = kp.last?.value { parts.append(String(format: "Kp %.1f", k)) }
        if let v = xray.last?.value { parts.append("Flare \(SpaceWeather.flareClass(v))") }
        if !parts.isEmpty { draw(parts.joined(separator: " · "), at: NSPoint(x: x, y: y), size: 11, color: textColor); y -= 15 }
        if let f = flux { draw(String(format: "SFI %.0f", f), at: NSPoint(x: x, y: y), size: 11, color: textColor); y -= 15 }
        var wind: [String] = []
        if let v = windSpeed { wind.append(String(format: "Wind %.0f km/s", v)) }
        if let v = bz { wind.append(String(format: "Bz %+.0f nT", v)) }
        if !wind.isEmpty { draw(wind.joined(separator: " · "), at: NSPoint(x: x, y: y), size: 11, color: textColor); y -= 15 }
        // D-RAP: the highest frequency with 1 dB of absorption, here and at
        // worst; red when it reaches the HF bands, the proton message if any.
        if let a = absorption {
            let me = locator.isEmpty ? nil : Maidenhead.coordinates(locator)
            let here = me.flatMap { a.value(latitude: $0.latitude, longitude: $0.longitude) }
            let worst = a.maximum
            let protons = !a.protonMessage.isEmpty && !a.protonMessage.lowercased().hasPrefix("normal")
            let text: String
            let color: NSColor
            if let here, here >= 1 {
                text = String(format: "Absorption here ≤ %.0f MHz", here)
                color = here >= 10 ? Self.storm : Self.unsettled
            } else if protons {
                text = "Polar absorption (protons)"
                color = Self.unsettled
            } else if worst >= 1 {
                text = String(format: "Absorption: none (max %.0f MHz)", worst)
                color = textColor
            } else {
                text = "Absorption: none"
                color = textColor
            }
            draw(text, at: NSPoint(x: x, y: y), size: 11, color: color)
        }
        draw(SpaceWeather.credit, at: NSPoint(x: x, y: 4), size: 9, color: titleColor)
    }
}

// MARK: - Activity tab

/// PHONE's Activity tab: what is spotted now (DX Cluster, RBN), per HF
/// band and continent, heard from the station's continent; on the right
/// the totals, the busiest band and the bands open to DX.
final class BandActivityView: NSView {
    var activity: BandActivity? { didSet { needsDisplay = true } }
    /// The station's continent ("EU"), nil: every spotter counted.
    var from: String? { didSet { needsDisplay = true } }
    var minutes = 15 { didSet { needsDisplay = true } }
    /// Why there are no spots (feeds off…), nil when they come in.
    var notice: String? { didSet { needsDisplay = true } }

    @IBInspectable var titleColor: NSColor = .secondaryLabelColor
    @IBInspectable var textColor: NSColor = .labelColor
    @IBInspectable var cellColor: NSColor = NSColor(srgbRed: 0.05, green: 0.10, blue: 0.17, alpha: 1)
    @IBInspectable var hotColor: NSColor = NSColor(srgbRed: 0.35, green: 0.85, blue: 0.40, alpha: 1)

    private func draw(_ s: String, at p: NSPoint, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor, centered: Bool = false) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        let t = s as NSString
        let w = centered ? t.size(withAttributes: a).width : 0
        t.draw(at: NSPoint(x: p.x - w / 2, y: p.y), withAttributes: a)
    }

    override func draw(_ dirtyRect: NSRect) {
        let h = bounds.height
        let bands = BandActivity.bands, conts = BandActivity.continents
        let grid = NSRect(x: 4, y: 4, width: 466, height: h - 8)
        let labelW: CGFloat = 26, headerH: CGFloat = 16
        let cw = (grid.width - labelW) / CGFloat(bands.count)
        let ch = (grid.height - headerH) / CGFloat(conts.count)
        let maxCount = max(activity?.counts.flatMap { $0 }.max() ?? 0, 1)

        for (b, band) in bands.enumerated() {
            draw("\(band.meters)", at: NSPoint(x: grid.minX + labelW + (CGFloat(b) + 0.5) * cw, y: grid.maxY - 13),
                 size: 10, weight: .semibold, color: titleColor, centered: true)
        }
        for (c, cont) in conts.enumerated() {
            let y = grid.maxY - headerH - CGFloat(c + 1) * ch
            draw(cont, at: NSPoint(x: grid.minX, y: y + ch / 2 - 7), size: 10, weight: cont == from ? .bold : .semibold,
                 color: cont == from ? textColor : titleColor)
            for b in bands.indices {
                let r = NSRect(x: grid.minX + labelW + CGFloat(b) * cw + 1, y: y + 1, width: cw - 2, height: ch - 2)
                let n = activity?.counts[b][c] ?? 0
                cellColor.setFill()
                NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
                guard n > 0 else { continue }
                // Brighter with more spots (log, so a few still show).
                let t = CGFloat(log(Double(n) + 1) / log(Double(maxCount) + 1))
                hotColor.withAlphaComponent(0.2 + 0.75 * t).setFill()
                NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
                draw("\(n)", at: NSPoint(x: r.midX, y: r.midY - 7), size: 10, weight: .semibold,
                     color: t > 0.6 ? .black : textColor, centered: true)
            }
        }

        // Right column.
        let x = grid.maxX + 14
        var y = h - 20
        func line(_ s: String, size: CGFloat = 11, weight: NSFont.Weight = .regular, color: NSColor? = nil) {
            draw(s, at: NSPoint(x: x, y: y), size: size, weight: weight, color: color ?? textColor)
            y -= 15
        }
        line(from.map { "Heard from \($0)" } ?? "All spotters", size: 13, weight: .semibold)
        y -= 2
        if let notice {
            line(notice, color: titleColor)
        } else if let a = activity {
            line("\(a.total) spots, last \(minutes) min")
            if let best = a.busiest { line("Busiest: \(best.meters) m → \(best.continent)") }
            // Bands where other continents are heard: open to DX.
            let own = from.flatMap { conts.firstIndex(of: $0) }
            let dx = bands.indices.filter { b in a.counts[b].indices.contains { $0 != own && a.counts[b][$0] > 0 } }
            if !dx.isEmpty { line("DX on " + dx.map { "\(bands[$0].meters)" }.joined(separator: " ") + " m") }
            if a.elsewhere > 0 { line("\(a.elsewhere) spotted from elsewhere", color: titleColor) }
        }
        draw("DX Cluster · RBN", at: NSPoint(x: x, y: 4), size: 9, color: titleColor)
    }
}
