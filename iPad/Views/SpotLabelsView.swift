import UIKit
import ShackCore
import X6100Kit

/// A DX spot as the waterfall shows it.
struct SpotLabel: Equatable {
    var hz: Int
    var text: String
    var color: UIColor
}

/// The DX spots over the top of the waterfall, as on the Mac: a tag with
/// the callsign at its frequency, in up to four rows so that close ones do
/// not overlap (the ones that find no room are left out), and a tick from
/// each tag up to the top edge. It takes no touches itself: the scope asks
/// `spot(at:)` on a tap, so a tap on a tag tunes to the spot.
final class SpotLabelsView: UIView {
    var labels: [SpotLabel] = [] { didSet { if labels != oldValue { relayout() } } }
    var geometry: ScopeGeometry? { didSet { if geometry != oldValue { relayout() } } }

    static let font = UIFont.systemFont(ofSize: 11, weight: .semibold)
    private static let rowHeight: CGFloat = 17
    private static let maxRows = 4
    /// Free waterfall above the first row of tags (the ticks run across it).
    @IBInspectable var topMargin: CGFloat = 14 { didSet { relayout() } }

    private struct Placed {
        var rect: CGRect
        var tickX: CGFloat
        var label: SpotLabel
    }

    private var placed: [Placed] = []
    private var laidOutWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != laidOutWidth { relayout() }
    }

    /// The frequency of the tag under `p` (this view's coordinates).
    func spot(at p: CGPoint) -> Int? {
        placed.last { $0.rect.insetBy(dx: -4, dy: -4).contains(p) }?.label.hz
    }

    private func relayout() {
        placed = []
        laidOutWidth = bounds.width
        guard let g = geometry, bounds.width > 0 else { setNeedsDisplay(); return }
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font]
        var rowEnds = [CGFloat](repeating: -.infinity, count: Self.maxRows)
        let visible = labels.compactMap { l -> (CGFloat, SpotLabel)? in
            g.x(for: l.hz, width: bounds.width).map { ($0, l) }
        }.sorted { $0.0 < $1.0 }
        for (x, l) in visible {
            let w = (l.text as NSString).size(withAttributes: attributes).width + 10
            var left = (x - w / 2).rounded()
            left = min(max(left, 0), bounds.width - w)
            guard let row = rowEnds.firstIndex(where: { left >= $0 + 2 }) else { continue }
            rowEnds[row] = left + w
            let y = topMargin + CGFloat(row) * (Self.rowHeight + 2)
            placed.append(Placed(rect: CGRect(x: left, y: y, width: w, height: Self.rowHeight),
                                 tickX: x.rounded() + 0.5, label: l))
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        // The ticks first: a lower tag's tick passes behind the tags above.
        for p in placed {
            let tick = UIBezierPath()
            tick.move(to: CGPoint(x: p.tickX, y: p.rect.minY))
            tick.addLine(to: CGPoint(x: p.tickX, y: 0))
            p.label.color.setStroke()
            tick.lineWidth = 1
            tick.stroke()
        }
        for p in placed {
            p.label.color.withAlphaComponent(p.label.color.cgColor.alpha * 0.85).setFill()
            UIBezierPath(roundedRect: p.rect, cornerRadius: 3).fill()
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: UIColor.black]
            let s = p.label.text as NSString
            let size = s.size(withAttributes: attributes)
            s.draw(at: CGPoint(x: p.rect.midX - size.width / 2, y: p.rect.midY - size.height / 2), withAttributes: attributes)
        }
    }
}

extension SpotLabel {
    /// Colours, as on the Mac: a person's spot amber, RBN CW/RTTY cyan,
    /// RBN digital violet; older ones fainter.
    init(_ spot: DXSpot, maxAge: TimeInterval, now: Date = Date()) {
        let base: UIColor
        if spot.source == .cluster {
            base = UIColor(red: 1.0, green: 0.78, blue: 0.25, alpha: 1)
        } else if let m = spot.mode, ["CW", "RTTY"].contains(m) {
            base = UIColor(red: 0.35, green: 0.85, blue: 1.0, alpha: 1)
        } else {
            base = UIColor(red: 0.8, green: 0.6, blue: 1.0, alpha: 1)
        }
        let age = min(max(now.timeIntervalSince(spot.time) / max(maxAge, 1), 0), 1)
        self.init(hz: spot.frequency, text: spot.call, color: base.withAlphaComponent(CGFloat(1 - 0.55 * age)))
    }
}
