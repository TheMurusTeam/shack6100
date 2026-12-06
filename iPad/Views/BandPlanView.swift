import UIKit
import ShackCore
import X6100Kit

/// The Mac's band plan stripe for UIKit, between the spectrum and the
/// waterfall: one colour per kind of segment, its short name where it fits,
/// centres of activity and CB channels as small marks. Touch is handled by
/// ScopeViewController (a tap tunes; a long press shows `details(atX:)`,
/// the Mac's tooltip).
final class BandPlanView: UIView {
    var plan: BandPlan = .region1 { didSet { setNeedsDisplay() } }

    /// The band edges shown, from the scope.
    var geometry: ScopeGeometry? {
        didSet { if geometry != oldValue { setNeedsDisplay() } }
    }

    // Style (Attributes inspector).
    @IBInspectable var cwColor: UIColor = .systemBlue { didSet { setNeedsDisplay() } }
    @IBInspectable var digitalColor: UIColor = .systemGreen { didSet { setNeedsDisplay() } }
    @IBInspectable var unattendedColor: UIColor = .systemTeal { didSet { setNeedsDisplay() } }
    @IBInspectable var beaconColor: UIColor = .systemPink { didSet { setNeedsDisplay() } }
    @IBInspectable var allModesColor: UIColor = .systemOrange { didSet { setNeedsDisplay() } }
    @IBInspectable var fmColor: UIColor = .systemYellow { didSet { setNeedsDisplay() } }
    @IBInspectable var satelliteColor: UIColor = .systemPurple { didSet { setNeedsDisplay() } }
    @IBInspectable var broadcastColor: UIColor = .systemBrown { didSet { setNeedsDisplay() } }
    @IBInspectable var cbColor: UIColor = .systemCyan { didSet { setNeedsDisplay() } }
    /// Outside every band (nil = transparent).
    @IBInspectable var outsideColor: UIColor? = UIColor(white: 0.12, alpha: 1) { didSet { setNeedsDisplay() } }
    @IBInspectable var textColor: UIColor = UIColor(white: 0, alpha: 0.85) { didSet { setNeedsDisplay() } }
    @IBInspectable var markerColor: UIColor = .white { didSet { setNeedsDisplay() } }
    @IBInspectable var fontSize: CGFloat = 10 { didSet { setNeedsDisplay() } }
    /// Thin dark line between adjacent segments.
    @IBInspectable var showSeparators: Bool = true { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        contentMode = .redraw
    }

    func color(for kind: BandSegment.Kind) -> UIColor {
        switch kind {
        case .cw: return cwColor
        case .digital: return digitalColor
        case .unattended: return unattendedColor
        case .beacon: return beaconColor
        case .allModes: return allModesColor
        case .fm: return fmColor
        case .satellite: return satelliteColor
        case .broadcast: return broadcastColor
        case .cb: return cbColor
        }
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        if let outsideColor {
            outsideColor.setFill()
            ctx.fill(bounds)
        }
        guard let g = geometry, g.span > 0 else { return }
        let w = bounds.width

        func x(_ hz: Int) -> CGFloat {
            CGFloat(Double(hz - g.lower) / Double(g.span)) * w
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: textColor,
        ]

        for seg in plan.segments(from: g.lower, to: g.upper) {
            let x0 = max(x(seg.lower), 0), x1 = min(x(seg.upper), w)
            guard x1 > x0 else { continue }
            let r = CGRect(x: x0, y: 0, width: x1 - x0, height: bounds.height)
            color(for: seg.kind).setFill()
            ctx.fill(r)
            if showSeparators {
                UIColor(white: 0, alpha: 0.5).setFill()
                ctx.fill(CGRect(x: x0.rounded(), y: 0, width: 1, height: bounds.height))
            }

            // Label: broadcast and CB by band name, the others by kind.
            let label = (seg.kind == .broadcast || seg.kind == .cb) ? seg.band : seg.kind.shortLabel
            let text = label as NSString
            let size = text.size(withAttributes: attributes)
            if size.width + 4 <= r.width {
                text.draw(at: CGPoint(x: r.midX - size.width / 2, y: (bounds.height - size.height) / 2),
                          withAttributes: attributes)
            }
        }

        // Centres of activity and CB channels: a small tick at the top,
        // drawn only when they are far enough apart to be told apart.
        let markers = plan.markers(from: g.lower, to: g.upper)
        let spacing = markers.count > 1 ? w / CGFloat(markers.count) : w
        if spacing >= 3 {
            markerColor.setFill()
            for marker in markers {
                let mx = x(marker.frequency).rounded()
                let tick = UIBezierPath()
                tick.move(to: CGPoint(x: mx - 3, y: 0))
                tick.addLine(to: CGPoint(x: mx + 3, y: 0))
                tick.addLine(to: CGPoint(x: mx, y: 4))
                tick.close()
                tick.fill()
            }
        }
    }

    // MARK: Details

    /// What is at `px`: the marker near it, the segment (band, edges, kind,
    /// bandwidth, detail); the Mac's tooltip.
    func details(atX px: CGFloat) -> String? {
        guard let g = geometry, g.span > 0, bounds.width > 0 else { return nil }
        let hz = g.frequency(atX: px, width: bounds.width)
        let hzPerPoint = Double(g.span) / Double(bounds.width)

        var lines: [String] = []
        // A marker within 8 points of the finger.
        if let marker = plan.markers(from: hz - Int(8 * hzPerPoint), to: hz + Int(8 * hzPerPoint))
            .min(by: { abs($0.frequency - hz) < abs($1.frequency - hz) }) {
            lines.append("\(Self.kHz(marker.frequency)) kHz — \(marker.label)")
        }
        if let seg = plan.segment(at: hz) {
            var line = "\(seg.band): \(Self.kHz(seg.lower))–\(Self.kHz(seg.upper)) kHz · \(seg.kind.name)"
            if let bw = seg.maxBandwidth {
                line += bw >= 1000 ? " · max \(Double(bw) / 1000) kHz" : " · max \(bw) Hz"
            }
            lines.append(line)
            if !seg.detail.isEmpty { lines.append(seg.detail) }
        } else {
            lines.append("Outside the bands of \(plan.name)")
        }
        return lines.joined(separator: "\n")
    }

    private static func kHz(_ hz: Int) -> String {
        hz % 1000 == 0 ? "\(hz / 1000)" : String(format: "%.1f", Double(hz) / 1000)
    }
}
