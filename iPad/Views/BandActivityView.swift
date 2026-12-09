import UIKit
import ShackCore
import X6100Kit

/// PHONE's Activity tab, as on the Mac: what is spotted now (DX Cluster,
/// RBN), per HF band and continent, heard from the station's continent; on
/// the right the totals, the busiest band and the bands open to DX.
final class BandActivityView: UIView {
    var activity: BandActivity? { didSet { setNeedsDisplay() } }
    /// The station's continent ("EU"), nil: every spotter counted.
    var from: String? { didSet { setNeedsDisplay() } }
    var minutes = 15 { didSet { setNeedsDisplay() } }
    /// Why there are no spots (feeds off…), nil when they come in.
    var notice: String? { didSet { setNeedsDisplay() } }

    /// The text under the picture instead of on its right: the iPhone's
    /// BANDS (Pocket), set in PocketBands.xib. Off on the iPad.
    @IBInspectable var stacked: Bool = false { didSet { setNeedsDisplay() } }
    @IBInspectable var titleColor: UIColor = .secondaryLabel
    @IBInspectable var textColor: UIColor = .label
    @IBInspectable var cellColor: UIColor = UIColor(red: 0.05, green: 0.10, blue: 0.17, alpha: 1)
    @IBInspectable var hotColor: UIColor = UIColor(red: 0.35, green: 0.85, blue: 0.40, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        contentMode = .redraw
    }

    private func draw(_ s: String, at p: CGPoint, size: CGFloat, weight: UIFont.Weight = .regular,
                      color: UIColor, centered: Bool = false) {
        let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        let t = s as NSString
        let w = centered ? t.size(withAttributes: a).width : 0
        t.draw(at: CGPoint(x: p.x - w / 2, y: p.y), withAttributes: a)
    }

    override func draw(_ rect: CGRect) {
        let bands = BandActivity.bands, conts = BandActivity.continents
        let grid = stacked ? CGRect(x: 4, y: 4, width: bounds.width - 8, height: 220)
            : CGRect(x: 4, y: 4, width: min(330, bounds.width * 0.62), height: bounds.height - 8)
        let labelW: CGFloat = 26, headerH: CGFloat = 16
        let cw = (grid.width - labelW) / CGFloat(bands.count)
        let ch = (grid.height - headerH) / CGFloat(conts.count)
        let maxCount = max(activity?.counts.flatMap { $0 }.max() ?? 0, 1)

        for (b, band) in bands.enumerated() {
            draw("\(band.meters)", at: CGPoint(x: grid.minX + labelW + (CGFloat(b) + 0.5) * cw, y: grid.minY),
                 size: 10, weight: .semibold, color: titleColor, centered: true)
        }
        for (c, cont) in conts.enumerated() {
            let y = grid.minY + headerH + CGFloat(c) * ch
            draw(cont, at: CGPoint(x: grid.minX, y: y + ch / 2 - 7), size: 10, weight: cont == from ? .bold : .semibold,
                 color: cont == from ? textColor : titleColor)
            for b in bands.indices {
                let r = CGRect(x: grid.minX + labelW + CGFloat(b) * cw + 1, y: y + 1, width: cw - 2, height: ch - 2)
                let n = activity?.counts[b][c] ?? 0
                cellColor.setFill()
                UIBezierPath(roundedRect: r, cornerRadius: 3).fill()
                guard n > 0 else { continue }
                // Brighter with more spots (log, so a few still show).
                let t = CGFloat(log(Double(n) + 1) / log(Double(maxCount) + 1))
                hotColor.withAlphaComponent(0.2 + 0.75 * t).setFill()
                UIBezierPath(roundedRect: r, cornerRadius: 3).fill()
                draw("\(n)", at: CGPoint(x: r.midX, y: r.midY - 7), size: 10, weight: .semibold,
                     color: t > 0.6 ? .black : textColor, centered: true)
            }
        }

        // Right column (under the grid, stacked).
        let x = stacked ? 8 : grid.maxX + 14
        var y: CGFloat = stacked ? grid.maxY + 12 : 4
        /// A line, wrapped to the width left.
        func line(_ s: String, size: CGFloat = 12, weight: UIFont.Weight = .regular, color: UIColor? = nil) {
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size, weight: weight),
                                                    .foregroundColor: color ?? textColor]
            let box = CGSize(width: max(bounds.width - x - 4, 40), height: 200)
            let r = (s as NSString).boundingRect(with: box, options: .usesLineFragmentOrigin, attributes: a, context: nil)
            (s as NSString).draw(with: CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: box.width, height: ceil(r.height))),
                                 options: .usesLineFragmentOrigin, attributes: a, context: nil)
            y += ceil(r.height) + 5
        }
        line(from.map { "Heard from \($0)" } ?? "All spotters", size: 13, weight: .semibold)
        y += 2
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
        draw("DX Cluster · RBN", at: CGPoint(x: x, y: bounds.height - 16), size: 9, color: titleColor)
    }
}
