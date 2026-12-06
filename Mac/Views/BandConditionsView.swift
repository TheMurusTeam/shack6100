import AppKit
import ShackCore
import X6100Kit

/// The band conditions: four groups of bands, the rating for now (day or
/// night at the station's locator) large, the other one small; below,
/// day/night and the next change, SFI, K and the geomagnetic field.
final class BandConditionsView: NSView {
    var conditions: SolarConditions? { didSet { needsDisplay = true } }
    /// The station's locator (7E 03); empty: both columns, no day/night.
    var locator = "" { didSet { if locator != oldValue { needsDisplay = true } } }
    var error: String? { didSet { needsDisplay = true } }

    @IBInspectable var titleColor: NSColor = .secondaryLabelColor
    @IBInspectable var textColor: NSColor = .labelColor
    @IBInspectable var goodColor: NSColor = NSColor(srgbRed: 0.3, green: 0.85, blue: 0.4, alpha: 1)
    @IBInspectable var fairColor: NSColor = NSColor(srgbRed: 1.0, green: 0.82, blue: 0.25, alpha: 1)
    @IBInspectable var poorColor: NSColor = NSColor(srgbRed: 1.0, green: 0.4, blue: 0.35, alpha: 1)

    override var isFlipped: Bool { true }

    private func color(_ r: SolarConditions.Rating?) -> NSColor {
        switch r {
        case .good?: return goodColor
        case .fair?: return fairColor
        case .poor?: return poorColor
        case nil: return titleColor
        }
    }

    private static let localTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private func draw(_ s: String, at p: NSPoint, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor, right: Bool = false) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        let t = s as NSString
        let x = right ? p.x - t.size(withAttributes: a).width : p.x
        t.draw(at: NSPoint(x: x, y: p.y), withAttributes: a)
    }

    override func draw(_ dirtyRect: NSRect) {
        if bounds.width >= 480 { drawWide(); return }
        let w = bounds.width
        let now = Date()
        let coords = locator.isEmpty ? nil : Maidenhead.coordinates(locator)
        let isDay = coords.map { Sun.isDay(at: now, latitude: $0.latitude, longitude: $0.longitude) }

        draw("BAND CONDITIONS", at: NSPoint(x: 6, y: 4), size: 11, weight: .bold, color: titleColor)
        if let isDay {
            draw("\(isDay ? "Day" : "Night") at \(locator.prefix(4).uppercased())", at: NSPoint(x: w - 6, y: 4),
                 size: 11, weight: .semibold, color: textColor, right: true)
        }

        guard let c = conditions else {
            draw(error.map { "Band conditions not available: \($0)" } ?? "Loading band conditions…",
                 at: NSPoint(x: 6, y: 40), size: 11, color: titleColor)
            return
        }

        // Rows: the group, now (large), the other half of the day (small).
        let top: CGFloat = 26, rowH: CGFloat = 25
        if isDay == nil {
            draw("Day", at: NSPoint(x: 120, y: top - 4), size: 10, color: titleColor)
            draw("Night", at: NSPoint(x: 220, y: top - 4), size: 10, color: titleColor)
        }
        for (i, g) in c.groups.prefix(4).enumerated() {
            let y = top + CGFloat(i) * rowH + (isDay == nil ? 8 : 0)
            let name = g.name.replacingOccurrences(of: "m-", with: "–")
            draw(name, at: NSPoint(x: 6, y: y + 2), size: 13, weight: .medium, color: textColor)
            if let isDay {
                let nowRating = isDay ? g.day : g.night
                let other = isDay ? g.night : g.day
                draw(nowRating?.rawValue ?? "–", at: NSPoint(x: 120, y: y), size: 16, weight: .bold, color: color(nowRating))
                draw("\(isDay ? "night" : "day"): \(other?.rawValue ?? "–")", at: NSPoint(x: 220, y: y + 4),
                     size: 11, color: color(other).withAlphaComponent(0.8))
            } else {
                draw(g.day?.rawValue ?? "–", at: NSPoint(x: 120, y: y), size: 15, weight: .bold, color: color(g.day))
                draw(g.night?.rawValue ?? "–", at: NSPoint(x: 220, y: y), size: 15, weight: .bold, color: color(g.night))
            }
        }

        // Footer: day/night change, solar data, source.
        var parts: [String] = []
        if let coords, let isDay,
           let change = Sun.nextChange(after: now, latitude: coords.latitude, longitude: coords.longitude) {
            parts.append("\(isDay ? "Sunset" : "Sunrise") \(Self.localTime.string(from: change))")
        } else if coords == nil {
            parts.append("Locator not set on the radio")
        }
        if !c.solarFlux.isEmpty { parts.append("SFI \(c.solarFlux)") }
        if !c.kIndex.isEmpty { parts.append("K \(c.kIndex)") }
        if !c.geomagField.isEmpty { parts.append(c.geomagField.capitalized) }
        let footerY = bounds.height - 30
        draw(parts.joined(separator: " · "), at: NSPoint(x: 6, y: footerY), size: 11, color: textColor)
        draw("\(SolarConditions.credit) · \(c.updated)", at: NSPoint(x: 6, y: footerY + 15), size: 9, color: titleColor)
    }

    /// In a tab of PHONE's info frame (wide, the tab names it): the bands
    /// on the left, day/night and the solar data on the right.
    private func drawWide() {
        let now = Date()
        let coords = locator.isEmpty ? nil : Maidenhead.coordinates(locator)
        let isDay = coords.map { Sun.isDay(at: now, latitude: $0.latitude, longitude: $0.longitude) }
        guard let c = conditions else {
            draw(error.map { "Band conditions not available: \($0)" } ?? "Loading band conditions…",
                 at: NSPoint(x: 8, y: 8), size: 11, color: titleColor)
            return
        }
        let top: CGFloat = 8, rowH: CGFloat = 25, colNow: CGFloat = 120, colOther: CGFloat = 220
        if isDay == nil {
            draw("Day", at: NSPoint(x: colNow, y: top - 4), size: 10, color: titleColor)
            draw("Night", at: NSPoint(x: colOther, y: top - 4), size: 10, color: titleColor)
        }
        for (i, g) in c.groups.prefix(4).enumerated() {
            let y = top + CGFloat(i) * rowH + (isDay == nil ? 8 : 0)
            let name = g.name.replacingOccurrences(of: "m-", with: "–")
            draw(name, at: NSPoint(x: 8, y: y + 2), size: 13, weight: .medium, color: textColor)
            if let isDay {
                let nowRating = isDay ? g.day : g.night
                let other = isDay ? g.night : g.day
                draw(nowRating?.rawValue ?? "–", at: NSPoint(x: colNow, y: y), size: 16, weight: .bold, color: color(nowRating))
                draw("\(isDay ? "night" : "day"): \(other?.rawValue ?? "–")", at: NSPoint(x: colOther, y: y + 4),
                     size: 11, color: color(other).withAlphaComponent(0.8))
            } else {
                draw(g.day?.rawValue ?? "–", at: NSPoint(x: colNow, y: y), size: 15, weight: .bold, color: color(g.day))
                draw(g.night?.rawValue ?? "–", at: NSPoint(x: colOther, y: y), size: 15, weight: .bold, color: color(g.night))
            }
        }

        // Right column.
        let x = max(bounds.width * 0.52, 330)
        var y = top
        func line(_ s: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor? = nil) {
            draw(s, at: NSPoint(x: x, y: y), size: size, weight: weight, color: color ?? textColor)
            y += size + 7
        }
        if let isDay {
            line("\(isDay ? "Day" : "Night") at \(locator.prefix(4).uppercased())", size: 13, weight: .semibold)
            if let coords, let change = Sun.nextChange(after: now, latitude: coords.latitude, longitude: coords.longitude) {
                line("\(isDay ? "Sunset" : "Sunrise") \(Self.localTime.string(from: change))")
            }
        } else {
            line("Locator not set on the radio", color: titleColor)
        }
        var solar: [String] = []
        if !c.solarFlux.isEmpty { solar.append("SFI \(c.solarFlux)") }
        if !c.kIndex.isEmpty { solar.append("K \(c.kIndex)") }
        if !solar.isEmpty { line(solar.joined(separator: " · ")) }
        if !c.geomagField.isEmpty { line("Geomagnetic field: \(c.geomagField.capitalized)") }
        draw("\(SolarConditions.credit) · \(c.updated)", at: NSPoint(x: x, y: bounds.height - 16), size: 9, color: titleColor)
    }
}
