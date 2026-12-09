import UIKit
import ShackCore
import X6100Kit

/// The band conditions, as the Mac's PHONE info tab: the four groups of
/// bands on the left, the rating for now (day or night at the station's
/// locator) large, the other one small; on the right day/night, the next
/// change, SFI, K and the geomagnetic field.
final class BandConditionsView: UIView {
    var conditions: SolarConditions? { didSet { setNeedsDisplay() } }
    /// The station's locator (7E 03); empty: both columns, no day/night.
    var locator = "" { didSet { if locator != oldValue { setNeedsDisplay() } } }
    var error: String? { didSet { setNeedsDisplay() } }

    /// The text under the picture instead of on its right: the iPhone's
    /// BANDS (Pocket), set in PocketBands.xib. Off on the iPad.
    @IBInspectable var stacked: Bool = false { didSet { setNeedsDisplay() } }
    @IBInspectable var titleColor: UIColor = .secondaryLabel
    @IBInspectable var textColor: UIColor = .label
    @IBInspectable var goodColor: UIColor = UIColor(red: 0.3, green: 0.85, blue: 0.4, alpha: 1)
    @IBInspectable var fairColor: UIColor = UIColor(red: 1.0, green: 0.82, blue: 0.25, alpha: 1)
    @IBInspectable var poorColor: UIColor = UIColor(red: 1.0, green: 0.4, blue: 0.35, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        contentMode = .redraw
    }

    private func color(_ r: SolarConditions.Rating?) -> UIColor {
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

    private func draw(_ s: String, at p: CGPoint, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor) {
        let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        (s as NSString).draw(at: p, withAttributes: a)
    }

    override func draw(_ rect: CGRect) {
        let now = Date()
        let coords = locator.isEmpty ? nil : Maidenhead.coordinates(locator)
        let isDay = coords.map { Sun.isDay(at: now, latitude: $0.latitude, longitude: $0.longitude) }
        guard let c = conditions else {
            draw(error.map { "Band conditions not available: \($0)" } ?? "Loading band conditions…",
                 at: CGPoint(x: 8, y: 8), size: 12, color: titleColor)
            return
        }
        let top: CGFloat = 8, rowH: CGFloat = 27, colNow: CGFloat = 120, colOther: CGFloat = 210
        if isDay == nil {
            draw("Day", at: CGPoint(x: colNow, y: top - 4), size: 10, color: titleColor)
            draw("Night", at: CGPoint(x: colOther, y: top - 4), size: 10, color: titleColor)
        }
        for (i, g) in c.groups.prefix(4).enumerated() {
            let y = top + CGFloat(i) * rowH + (isDay == nil ? 8 : 0)
            let name = g.name.replacingOccurrences(of: "m-", with: "–")
            draw(name, at: CGPoint(x: 8, y: y + 2), size: 14, weight: .medium, color: textColor)
            if let isDay {
                let nowRating = isDay ? g.day : g.night
                let other = isDay ? g.night : g.day
                draw(nowRating?.rawValue ?? "–", at: CGPoint(x: colNow, y: y), size: 17, weight: .bold, color: color(nowRating))
                draw("\(isDay ? "night" : "day"): \(other?.rawValue ?? "–")", at: CGPoint(x: colOther, y: y + 4),
                     size: 12, color: color(other).withAlphaComponent(0.8))
            } else {
                draw(g.day?.rawValue ?? "–", at: CGPoint(x: colNow, y: y), size: 16, weight: .bold, color: color(g.day))
                draw(g.night?.rawValue ?? "–", at: CGPoint(x: colOther, y: y), size: 16, weight: .bold, color: color(g.night))
            }
        }

        // Right column (under the groups, stacked).
        let x = stacked ? 8 : max(bounds.width * 0.55, 300)
        var y = stacked ? top + 4 * rowH + (isDay == nil ? 8 : 0) + 14 : top
        func line(_ s: String, size: CGFloat = 13, weight: UIFont.Weight = .regular, color: UIColor? = nil) {
            draw(s, at: CGPoint(x: x, y: y), size: size, weight: weight, color: color ?? textColor)
            y += size + 8
        }
        if let isDay {
            line("\(isDay ? "Day" : "Night") at \(locator.prefix(4).uppercased())", size: 14, weight: .semibold)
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
        draw("\(SolarConditions.credit) · \(c.updated)", at: CGPoint(x: x, y: bounds.height - 16), size: 9, color: titleColor)
    }
}
