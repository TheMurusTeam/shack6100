import UIKit
import ShackCore
import X6100Kit

// The Mac's MUF, Ionosphere and Space Wx tabs (Mac/Views/PropagationViews)
// for UIKit. They draw with y growing upwards, as on the Mac (YUpView), so
// that the maps and charts keep the Mac's arithmetic.

// MARK: - World map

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

    /// Draws land, night shading and the grid into `rect` (y up;
    /// equirectangular, longitudes −180…180, latitudes `lat`).
    static func draw(in rect: CGRect, lat: ClosedRange<Double>, now: Date, ctx: CGContext,
                     ocean: UIColor, land: UIColor, coast: UIColor) {
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.clip()
        ctx.setFillColor(ocean.cgColor)
        ctx.fill(rect)
        ctx.saveGState()
        ctx.concatenate(transform(rect, lat: lat))
        ctx.addPath(path)
        ctx.setFillColor(land.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        var t = transform(rect, lat: lat)
        if let coastPath = path.copy(using: &t) { ctx.addPath(coastPath) }
        ctx.setStrokeColor(coast.cgColor)
        ctx.setLineWidth(0.5)
        ctx.strokePath()
        drawNight(in: rect, lat: lat, now: now, ctx: ctx)
        ctx.restoreGState()
    }

    /// Night over a map: darker as the sun goes down (to −12°).
    static func drawNight(in rect: CGRect, lat: ClosedRange<Double>, now: Date, ctx: CGContext) {
        let cell: CGFloat = 3
        var y = rect.minY
        while y < rect.maxY {
            var x = rect.minX
            let la = lat.lowerBound + Double((y + cell / 2 - rect.minY) / rect.height) * (lat.upperBound - lat.lowerBound)
            while x < rect.maxX {
                let lo = -180 + Double((x + cell / 2 - rect.minX) / rect.width) * 360
                let e = Sun.elevation(at: now, latitude: la, longitude: lo)
                if e < 0 {
                    ctx.setFillColor(UIColor(white: 0, alpha: CGFloat(min(-e / 12, 1)) * 0.45).cgColor)
                    ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
                }
                x += cell
            }
            y += cell
        }
    }

    static func transform(_ rect: CGRect, lat: ClosedRange<Double>) -> CGAffineTransform {
        CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / 360, y: rect.height / (lat.upperBound - lat.lowerBound))
            .translatedBy(x: 180, y: -lat.lowerBound)
    }

    static func point(_ latitude: Double, _ longitude: Double, in rect: CGRect, lat: ClosedRange<Double>) -> CGPoint {
        CGPoint(x: rect.minX + CGFloat((longitude + 180) / 360) * rect.width,
                y: rect.minY + CGFloat((latitude - lat.lowerBound) / (lat.upperBound - lat.lowerBound)) * rect.height)
    }
}

// MARK: - MUF tab

/// PHONE's MUF tab: on the left the world with the ionosondes coloured by
/// their MUF(3000 km) (KC2G's data), night shaded, the station marked; on
/// the right the nearest station's numbers and the bands open to 3000 km.
final class MUFMapView: YUpView {
    var stations: [Ionosonde] = [] { didSet { setNeedsDisplay() } }
    var error: String? { didSet { setNeedsDisplay() } }
    var locator = "" { didSet { if locator != oldValue { setNeedsDisplay() } } }

    @IBInspectable var titleColor: UIColor = .secondaryLabel
    @IBInspectable var textColor: UIColor = .label
    @IBInspectable var oceanColor: UIColor = UIColor(red: 0.05, green: 0.10, blue: 0.17, alpha: 1)
    @IBInspectable var landColor: UIColor = UIColor(red: 0.20, green: 0.24, blue: 0.29, alpha: 1)
    @IBInspectable var coastColor: UIColor = UIColor(red: 0.35, green: 0.40, blue: 0.47, alpha: 1)
    /// The text under the picture instead of on its right: the iPhone's
    /// BANDS (Pocket), set in PocketBands.xib. Off on the iPad.
    @IBInspectable var stacked: Bool = false { didSet { setNeedsDisplay() } }

    /// The latitudes shown (no Antarctica, little Arctic).
    static let latitudes = -60.0 ... 80.0

    /// The map: as tall as the view, on the left; stacked (the iPhone), as
    /// wide as the view, at the top (y up).
    static func mapRect(in bounds: CGRect, lat: ClosedRange<Double>, stacked: Bool) -> CGRect {
        let span = lat.upperBound - lat.lowerBound
        if stacked {
            let w = bounds.width - 8
            let h = (w * span / 360).rounded()
            return CGRect(x: 4, y: bounds.height - 4 - h, width: w, height: h)
        }
        let h = bounds.height - 8
        return CGRect(x: 4, y: 4, width: (h * 360 / span).rounded(), height: h)
    }

    /// MUF colour, by the highest band it opens.
    static func color(_ muf: Double) -> UIColor {
        switch muf {
        case 28...: return UIColor(red: 0.95, green: 0.25, blue: 0.30, alpha: 1)
        case 21...: return UIColor(red: 1.00, green: 0.55, blue: 0.20, alpha: 1)
        case 14...: return UIColor(red: 1.00, green: 0.85, blue: 0.25, alpha: 1)
        case 10...: return UIColor(red: 0.35, green: 0.85, blue: 0.40, alpha: 1)
        case 7...: return UIColor(red: 0.30, green: 0.75, blue: 0.95, alpha: 1)
        default: return UIColor(red: 0.45, green: 0.45, blue: 0.95, alpha: 1)
        }
    }

    private static let legend: [(String, Double)] = [("<7", 5), ("7", 7), ("10", 10), ("14", 14), ("21", 21), ("28+", 28)]

    override func drawYUp(_ ctx: CGContext) {
        let now = Date()
        let lat = Self.latitudes
        let map = Self.mapRect(in: bounds, lat: lat, stacked: stacked)
        WorldLand.draw(in: map, lat: lat, now: now, ctx: ctx, ocean: oceanColor, land: landColor, coast: coastColor)

        let me = locator.isEmpty ? nil : Maidenhead.coordinates(locator)
        let nearest = me.flatMap { Ionosondes.nearest(stations, latitude: $0.latitude, longitude: $0.longitude, having: \.muf) }

        ctx.saveGState()
        UIBezierPath(roundedRect: map, cornerRadius: 6).addClip()
        for s in stations {
            guard let muf = s.muf, lat.contains(s.latitude) else { continue }
            let p = WorldLand.point(s.latitude, s.longitude, in: map, lat: lat)
            let r: CGFloat = 3.5
            let dot = UIBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            Self.color(muf).setFill()
            dot.fill()
            UIColor.black.withAlphaComponent(0.7).setStroke()
            dot.lineWidth = 0.75
            dot.stroke()
        }
        if let n = nearest {
            let p = WorldLand.point(n.station.latitude, n.station.longitude, in: map, lat: lat)
            let ring = UIBezierPath(ovalIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
            UIColor.white.setStroke()
            ring.lineWidth = 1.25
            ring.stroke()
        }
        if let me { stationCross(at: WorldLand.point(me.latitude, me.longitude, in: map, lat: lat)) }
        ctx.restoreGState()

        // Right column, from the top (under the map, stacked).
        let x = stacked ? 8 : map.maxX + 16
        var y = stacked ? map.minY - 22 : bounds.height - 18
        func line(_ s: String, size: CGFloat = 12, weight: UIFont.Weight = .regular, color: UIColor? = nil) {
            text(s, at: CGPoint(x: x, y: y), size: size, weight: weight, color: color ?? textColor)
            y -= 16
        }
        if stations.isEmpty {
            line(error.map { "Ionosonde data not available: \($0)" } ?? "Loading ionosonde data…", color: titleColor)
        } else if me == nil {
            line("Locator not set on the radio", color: titleColor)
        } else if let n = nearest, let muf = n.station.muf {
            y -= 8
            let big = String(format: "%.1f MHz", muf)
            text(big, at: CGPoint(x: x, y: y), size: 18, weight: .bold, color: Self.color(muf))
            let bw = textWidth(big, size: 18, weight: .bold)
            text("MUF 3000 km", at: CGPoint(x: x + bw + 8, y: y + 3), size: 10, weight: .semibold, color: titleColor)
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
            UIBezierPath(roundedRect: CGRect(x: lx, y: 20, width: 10, height: 10), cornerRadius: 2).fill()
            text(label, at: CGPoint(x: lx + 13, y: 18), size: 10, color: titleColor)
            lx += 13 + textWidth(label, size: 10) + 10
        }
        text("MHz", at: CGPoint(x: lx, y: 18), size: 10, color: titleColor)
        text(Ionosondes.credit, at: CGPoint(x: x, y: 4), size: 9, color: titleColor)
    }
}

// MARK: - Ionosphere tab

/// PHONE's Ionosphere tab: on the left the BoM's foF2 map (recoloured,
/// night shaded, the station marked), on the right foF2 at the station
/// and the bands for NVIS.
final class IonosphereMapView: YUpView {
    /// The map, recoloured (see color), row 0 north.
    private(set) var image: CGImage?
    var map: IonosphereMap? { didSet { image = map.flatMap(Self.render); setNeedsDisplay() } }
    var made: Date? { didSet { setNeedsDisplay() } }
    var error: String? { didSet { setNeedsDisplay() } }
    var locator = "" { didSet { if locator != oldValue { setNeedsDisplay() } } }

    @IBInspectable var titleColor: UIColor = .secondaryLabel
    @IBInspectable var textColor: UIColor = .label
    @IBInspectable var backColor: UIColor = UIColor(red: 0.05, green: 0.10, blue: 0.17, alpha: 1)
    /// The text under the picture instead of on its right: the iPhone's
    /// BANDS (Pocket), set in PocketBands.xib. Off on the iPad.
    @IBInspectable var stacked: Bool = false { didSet { setNeedsDisplay() } }

    /// foF2 class n (n to n + 1 MHz): blue (low) to red (high).
    static func color(_ n: Int) -> UIColor {
        let t = CGFloat(min(max(n, 1), 12) - 1) / 11
        return UIColor(hue: 0.68 * (1 - t), saturation: 0.75, brightness: 0.92, alpha: 1)
    }

    /// The classes in their colours (0, coasts and grid: dark, see-through).
    private static func render(_ m: IonosphereMap) -> CGImage? {
        var px = [UInt8](repeating: 0, count: m.width * m.height * 4)
        let colors: [(CGFloat, CGFloat, CGFloat)] = (1 ... 12).map {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color($0).getRed(&r, green: &g, blue: &b, alpha: &a)
            return (r, g, b)
        }
        for i in 0 ..< m.width * m.height {
            let k = Int(m.classes[i])
            if k == 0 {
                px[i * 4 + 3] = 150
                continue
            }
            let c = colors[k - 1]
            // Premultiplied: alpha 255, so the components as they are.
            px[i * 4] = UInt8(max(0, min(255, c.0 * 255)))
            px[i * 4 + 1] = UInt8(max(0, min(255, c.1 * 255)))
            px[i * 4 + 2] = UInt8(max(0, min(255, c.2 * 255)))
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

    override func drawYUp(_ ctx: CGContext) {
        let now = Date()
        let lat = MUFMapView.latitudes
        let rect = MUFMapView.mapRect(in: bounds, lat: lat, stacked: stacked)
        let me = locator.isEmpty ? nil : Maidenhead.coordinates(locator)

        ctx.saveGState()
        UIBezierPath(roundedRect: rect, cornerRadius: 6).addClip()
        backColor.setFill()
        ctx.fill(rect)
        if let image {
            // The rows of the latitudes shown (the image: 90° N at row 0).
            let ih = CGFloat(image.height)
            let top = ((90 - lat.upperBound) / 180) * ih, bottom = ((90 - lat.lowerBound) / 180) * ih
            if let part = image.cropping(to: CGRect(x: 0, y: top, width: CGFloat(image.width), height: bottom - top)) {
                ctx.interpolationQuality = .medium
                ctx.draw(part, in: rect)          // y up: the image the right way round
            }
            WorldLand.drawNight(in: rect, lat: lat, now: now, ctx: ctx)
        }
        if let me { stationCross(at: WorldLand.point(me.latitude, me.longitude, in: rect, lat: lat)) }
        ctx.restoreGState()

        // Right column (under the map, stacked).
        let x = stacked ? 8 : rect.maxX + 16
        var y = stacked ? rect.minY - 22 : bounds.height - 18
        func line(_ s: String, size: CGFloat = 12, weight: UIFont.Weight = .regular, color: UIColor? = nil) {
            text(s, at: CGPoint(x: x, y: y), size: size, weight: weight, color: color ?? textColor)
            y -= 16
        }
        if map == nil {
            line(error.map { "Ionospheric map not available: \($0)" } ?? "Loading the ionospheric map…", color: titleColor)
        } else if me == nil {
            line("Locator not set on the radio", color: titleColor)
        } else if let me, let k = map?.foF2Class(latitude: me.latitude, longitude: me.longitude) {
            y -= 8
            let big = "foF2 \(k)–\(k + 1) MHz"
            text(big, at: CGPoint(x: x, y: y), size: 18, weight: .bold, color: Self.color(k))
            let bw = textWidth(big, size: 18, weight: .bold)
            text("at \(locator.prefix(4).uppercased())", at: CGPoint(x: x + bw + 8, y: y + 3), size: 10,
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
            ctx.fill(CGRect(x: lx, y: 20, width: 14, height: 10))
            if n % 2 == 1 { text("\(n)", at: CGPoint(x: lx + 1, y: 31), size: 9, color: titleColor) }
            lx += 14
        }
        text("MHz", at: CGPoint(x: lx + 4, y: 18), size: 10, color: titleColor)
        text(IonosphereMap.credit, at: CGPoint(x: x, y: 4), size: 9, color: titleColor)
    }
}

// MARK: - Space weather tab

/// PHONE's Space Wx tab: Kp over 7 days (bars, NOAA's colours), the X-ray
/// flux over 6 hours (log, flare classes), and on the right the NOAA
/// scales now, the flare class, SFI and the solar wind.
final class SpaceWeatherView: YUpView {
    var kp: [SpaceWeather.Sample] = [] { didSet { setNeedsDisplay() } }
    var xray: [SpaceWeather.Sample] = [] { didSet { setNeedsDisplay() } }
    var scales: SpaceWeather.Scales? { didSet { setNeedsDisplay() } }
    var flux: Double? { didSet { setNeedsDisplay() } }
    var windSpeed: Double? { didSet { setNeedsDisplay() } }
    var bz: Double? { didSet { setNeedsDisplay() } }
    var absorption: SpaceWeather.Absorption? { didSet { setNeedsDisplay() } }
    /// The station's locator, for the absorption here.
    var locator = "" { didSet { if locator != oldValue { setNeedsDisplay() } } }
    var error: String? { didSet { setNeedsDisplay() } }

    @IBInspectable var titleColor: UIColor = .secondaryLabel
    @IBInspectable var textColor: UIColor = .label
    @IBInspectable var plotColor: UIColor = UIColor(red: 0.05, green: 0.10, blue: 0.17, alpha: 1)
    @IBInspectable var gridColor: UIColor = UIColor(white: 1, alpha: 0.12)
    /// The text under the picture instead of on its right: the iPhone's
    /// BANDS (Pocket), set in PocketBands.xib. Off on the iPad.
    @IBInspectable var stacked: Bool = false { didSet { setNeedsDisplay() } }

    static let quiet = UIColor(red: 0.35, green: 0.80, blue: 0.40, alpha: 1)
    static let unsettled = UIColor(red: 1.00, green: 0.80, blue: 0.25, alpha: 1)
    static let storm = UIColor(red: 0.95, green: 0.30, blue: 0.30, alpha: 1)

    static func kpColor(_ kp: Double) -> UIColor { kp >= 5 ? storm : kp >= 4 ? unsettled : quiet }
    static func scaleColor(_ n: Int) -> UIColor { n >= 3 ? storm : n >= 1 ? unsettled : quiet }

    private func plot(_ r: CGRect) {
        plotColor.setFill()
        UIBezierPath(roundedRect: r, cornerRadius: 6).fill()
    }

    override func drawYUp(_ ctx: CGContext) {
        let h = bounds.height
        // Stacked (the iPhone): the two charts side by side at the top, 140
        // high, the text under them.
        let chartTop = h - 18
        let chartBottom: CGFloat = stacked ? max(h - 18 - 140, 16) : 16
        if kp.isEmpty, xray.isEmpty, scales == nil {
            text(error.map { "Space weather not available: \($0)" } ?? "Loading space weather…",
                 at: CGPoint(x: 8, y: h - 20), size: 12, color: titleColor)
            return
        }

        // Kp, 7 days.
        let chartW: CGFloat = stacked ? ((bounds.width - 8 - 12) / 2).rounded(.down) : 250
        let kr = CGRect(x: 4, y: chartBottom, width: chartW, height: chartTop - chartBottom)
        text("Kp · 7 days", at: CGPoint(x: kr.minX + 2, y: chartTop + 2), size: 10, weight: .semibold, color: titleColor)
        plot(kr)
        let inner = kr.insetBy(dx: 4, dy: 4)
        for level in [3.0, 6.0] {
            let y = inner.minY + inner.height * CGFloat(level / 9)
            gridColor.setFill()
            ctx.fill(CGRect(x: inner.minX, y: y, width: inner.width, height: 0.5))
            text("\(Int(level))", at: CGPoint(x: inner.minX + 1, y: y + 1), size: 8, color: titleColor)
        }
        if let last = kp.last?.time {
            let span: TimeInterval = 7 * 86400, start = last.addingTimeInterval(-span + 3 * 3600)
            let barW = inner.width / 56
            for s in kp where s.time >= start {
                let x = inner.minX + CGFloat(s.time.timeIntervalSince(start) / (3 * 3600)) * barW
                let bh = max(inner.height * CGFloat(min(s.value, 9) / 9), 1)
                Self.kpColor(s.value).setFill()
                ctx.fill(CGRect(x: x + 0.5, y: inner.minY, width: max(barW - 1, 1), height: bh))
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
                    text(f.string(from: day), at: CGPoint(x: x, y: chartBottom - 14), size: 9, color: titleColor, centered: true)
                }
                day = day.addingTimeInterval(86400)
            }
        }

        // X-ray, 6 hours, log 1e-8…1e-3.
        let xr = CGRect(x: kr.maxX + 12, y: chartBottom, width: stacked ? chartW : 200, height: chartTop - chartBottom)
        text("X-rays · 6 hours", at: CGPoint(x: xr.minX + 2, y: chartTop + 2), size: 10, weight: .semibold, color: titleColor)
        plot(xr)
        let xi = xr.insetBy(dx: 4, dy: 4)
        func yOf(_ v: Double) -> CGFloat {
            xi.minY + xi.height * CGFloat((log10(max(v, 1e-9)) + 8) / 5)
        }
        for (i, l) in ["A", "B", "C", "M", "X"].enumerated() {
            let y = xi.minY + xi.height * CGFloat(i) / 5
            if i > 0 {
                gridColor.setFill()
                ctx.fill(CGRect(x: xi.minX, y: y, width: xi.width, height: 0.5))
            }
            text(l, at: CGPoint(x: xi.maxX - 1, y: y + 1), size: 8, weight: .semibold, color: titleColor, right: true)
        }
        if let last = xray.last?.time {
            let span: TimeInterval = 6 * 3600, start = last.addingTimeInterval(-span)
            let path = UIBezierPath()
            var started = false
            for s in xray where s.time >= start {
                let p = CGPoint(x: xi.minX + CGFloat(s.time.timeIntervalSince(start) / span) * xi.width,
                                y: min(max(yOf(s.value), xi.minY), xi.maxY))
                if started { path.addLine(to: p) } else { path.move(to: p); started = true }
            }
            path.lineWidth = 1.25
            UIColor(red: 1.0, green: 0.65, blue: 0.25, alpha: 1).setStroke()
            path.stroke()
            text("−6 h", at: CGPoint(x: xi.minX, y: chartBottom - 14), size: 9, color: titleColor)
            text("now", at: CGPoint(x: xi.maxX, y: chartBottom - 14), size: 9, color: titleColor, right: true)
        }

        // Right column (under the charts, stacked).
        let x = stacked ? 8 : xr.maxX + 14
        var y = stacked ? chartBottom - 40 : h - 26
        if let sc = scales {
            var bx = x
            for (name, n) in [("R", sc.r), ("S", sc.s), ("G", sc.g)] {
                let r = CGRect(x: bx, y: y - 2, width: 34, height: 20)
                Self.scaleColor(n).withAlphaComponent(0.85).setFill()
                UIBezierPath(roundedRect: r, cornerRadius: 5).fill()
                text("\(name)\(n)", at: CGPoint(x: r.midX, y: r.minY + 2), size: 13, weight: .bold, color: .black, centered: true)
                bx += 40
            }
            y -= 22
            let what = sc.r >= 1 ? "Radio blackout (day side)"
                : sc.g >= 1 ? "Geomagnetic storm"
                : (kp.last?.value ?? 0) >= 4 ? "Unsettled field" : "Quiet"
            text(what, at: CGPoint(x: x, y: y), size: 12, weight: .semibold, color: textColor)
            y -= 16
        }
        var parts: [String] = []
        if let k = kp.last?.value { parts.append(String(format: "Kp %.1f", k)) }
        if let v = xray.last?.value { parts.append("Flare \(SpaceWeather.flareClass(v))") }
        if !parts.isEmpty { text(parts.joined(separator: " · "), at: CGPoint(x: x, y: y), size: 12, color: textColor); y -= 16 }
        if let f = flux { text(String(format: "SFI %.0f", f), at: CGPoint(x: x, y: y), size: 12, color: textColor); y -= 16 }
        var wind: [String] = []
        if let v = windSpeed { wind.append(String(format: "Wind %.0f km/s", v)) }
        if let v = bz { wind.append(String(format: "Bz %+.0f nT", v)) }
        if !wind.isEmpty { text(wind.joined(separator: " · "), at: CGPoint(x: x, y: y), size: 12, color: textColor); y -= 16 }
        // D-RAP: the highest frequency with 1 dB of absorption, here and at
        // worst; red when it reaches the HF bands, the proton message if any.
        if let a = absorption {
            let me = locator.isEmpty ? nil : Maidenhead.coordinates(locator)
            let here = me.flatMap { a.value(latitude: $0.latitude, longitude: $0.longitude) }
            let worst = a.maximum
            let protons = !a.protonMessage.isEmpty && !a.protonMessage.lowercased().hasPrefix("normal")
            let line: String
            let color: UIColor
            if let here, here >= 1 {
                line = String(format: "Absorption here ≤ %.0f MHz", here)
                color = here >= 10 ? Self.storm : Self.unsettled
            } else if protons {
                line = "Polar absorption (protons)"
                color = Self.unsettled
            } else if worst >= 1 {
                line = String(format: "Absorption: none (max %.0f MHz)", worst)
                color = textColor
            } else {
                line = "Absorption: none"
                color = textColor
            }
            text(line, at: CGPoint(x: x, y: y), size: 12, color: color)
        }
        text(SpaceWeather.credit, at: CGPoint(x: x, y: 4), size: 9, color: titleColor)
    }
}
