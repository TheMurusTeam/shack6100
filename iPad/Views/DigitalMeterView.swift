import UIKit
import X6100Kit

/// A digital meter in three rows (bar and value), for narrow places: the
/// iPhone's FT8 strip (Pocket), where the analog SMeterView's small SWR and
/// ALC dials cannot be read.
///   - Receive: S (to S9+60 dB, red over S9); SWR and ALC dimmed.
///   - Transmit (`transmit` set, from 7E 04): PWR (0–10 W), SWR (1–3, yellow
///     from 1.5, red from 2) and ALC (0–10, red from 5).
@MainActor
final class DigitalMeterView: UIView {
    /// The S-meter in dBm (nil: not connected).
    var level: Double? { didSet { if level != oldValue { setNeedsDisplay() } } }
    /// The transmit meters; nil in receive.
    var transmit: TXMeter? { didSet { if transmit != oldValue { setNeedsDisplay() } } }

    private static let maxPower = 10.0
    private static let font = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        isOpaque = false
        contentMode = .redraw
    }

    private struct Row {
        var name: String
        var fraction: Double?           // nil: nothing to show
        var value: String
        var color: UIColor
    }

    private var rows: [Row] {
        if let tx = transmit {
            let swrF = tx.swr < 1 ? nil : min(max((tx.swr - 1) / 2, 0), 1)
            let swrColor: UIColor = tx.swr >= 2 ? .systemRed : (tx.swr >= 1.5 ? .systemYellow : .systemGreen)
            return [
                Row(name: "PWR", fraction: min(max(tx.power / Self.maxPower, 0), 1),
                    value: String(format: "%.1fW", tx.power), color: .systemOrange),
                Row(name: "SWR", fraction: swrF, value: tx.swr < 1 ? "–" : String(format: "%.1f", tx.swr), color: swrColor),
                Row(name: "ALC", fraction: min(max(tx.alc / 10, 0), 1),
                    value: String(format: "%.1f", tx.alc), color: tx.alc >= 5 ? .systemRed : .systemTeal),
            ]
        }
        let top = SMeter.s9 + 60
        let s = level.map { min(max(($0 - SMeter.s1) / (top - SMeter.s1), 0), 1) }
        let over = (level ?? -200) > SMeter.s9 + 0.5
        return [
            Row(name: "S", fraction: s, value: level.map { SMeter.label(dBm: $0) } ?? "–",
                color: over ? .systemRed : .systemGreen),
            Row(name: "SWR", fraction: nil, value: "–", color: .systemGreen),
            Row(name: "ALC", fraction: nil, value: "–", color: .systemTeal),
        ]
    }

    override func draw(_ rect: CGRect) {
        let rows = self.rows
        let rowH = bounds.height / CGFloat(rows.count)
        // Name, bar and value close together: the value right after the bar.
        let nameW: CGFloat = 22, valueW: CGFloat = 40, gap: CGFloat = 3
        let barX = nameW + gap
        let barW = max(bounds.width - barX - gap - valueW, 10)
        for (i, row) in rows.enumerated() {
            let y = CGFloat(i) * rowH
            let dim = row.fraction == nil
            let text: UIColor = dim ? .tertiaryLabel : .label
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: text]
            let h = (row.name as NSString).size(withAttributes: attributes).height
            (row.name as NSString).draw(at: CGPoint(x: 0, y: y + (rowH - h) / 2), withAttributes: attributes)
            let value = row.value as NSString
            value.draw(at: CGPoint(x: barX + barW + gap, y: y + (rowH - h) / 2), withAttributes: attributes)
            // The bar: a track, the level over it.
            let barH = max(min(rowH * 0.45, 7), 3)
            let track = CGRect(x: barX, y: y + (rowH - barH) / 2, width: barW, height: barH)
            UIColor(white: 0.22, alpha: 1).setFill()
            UIBezierPath(roundedRect: track, cornerRadius: barH / 2).fill()
            if let f = row.fraction, f > 0 {
                var fill = track
                fill.size.width = max(track.width * f, barH)
                row.color.setFill()
                UIBezierPath(roundedRect: fill, cornerRadius: barH / 2).fill()
            }
        }
    }
}
