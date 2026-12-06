import AppKit
import ShackCore
import X6100Kit

/// Band plan stripe for between the spectrum and the waterfall: one colour
/// per kind of segment, its short name where it fits, centres of activity
/// and CB channels as small marks. Hovering shows the details; clicking and
/// scrolling tune like the waterfall. Colours are set in the XIB.
final class BandPlanView: NSView {
    var onTune: ((Int) -> Void)?
    var onStep: ((Int) -> Void)?

    var plan: BandPlan = .region1 { didSet { needsDisplay = true } }

    /// The band edges shown, from the scope.
    var geometry: ScopeGeometry? {
        didSet { if geometry != oldValue { needsDisplay = true } }
    }

    // Style (Attributes inspector).
    @IBInspectable var cwColor: NSColor = .systemBlue { didSet { needsDisplay = true } }
    @IBInspectable var digitalColor: NSColor = .systemGreen { didSet { needsDisplay = true } }
    @IBInspectable var unattendedColor: NSColor = .systemTeal { didSet { needsDisplay = true } }
    @IBInspectable var beaconColor: NSColor = .systemPink { didSet { needsDisplay = true } }
    @IBInspectable var allModesColor: NSColor = .systemOrange { didSet { needsDisplay = true } }
    @IBInspectable var fmColor: NSColor = .systemYellow { didSet { needsDisplay = true } }
    @IBInspectable var satelliteColor: NSColor = .systemPurple { didSet { needsDisplay = true } }
    @IBInspectable var broadcastColor: NSColor = .systemBrown { didSet { needsDisplay = true } }
    @IBInspectable var cbColor: NSColor = .systemCyan { didSet { needsDisplay = true } }
    /// Outside every band (none = transparent).
    @IBInspectable var outsideColor: NSColor? = NSColor(calibratedWhite: 0.12, alpha: 1) { didSet { needsDisplay = true } }
    @IBInspectable var textColor: NSColor = NSColor(calibratedWhite: 0, alpha: 0.85) { didSet { needsDisplay = true } }
    @IBInspectable var markerColor: NSColor = .white { didSet { needsDisplay = true } }
    @IBInspectable var fontSize: CGFloat = 9 { didSet { needsDisplay = true } }
    /// Thin dark line between adjacent segments.
    @IBInspectable var showSeparators: Bool = true { didSet { needsDisplay = true } }

    private var stepper = ScrollStepper()

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    func color(for kind: BandSegment.Kind) -> NSColor {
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

    override func draw(_ dirtyRect: NSRect) {
        if let outsideColor {
            outsideColor.setFill()
            bounds.fill()
        }
        guard let g = geometry, g.span > 0 else { return }
        let w = bounds.width

        func x(_ hz: Int) -> CGFloat {
            CGFloat(Double(hz - g.lower) / Double(g.span)) * w
        }

        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]

        for seg in plan.segments(from: g.lower, to: g.upper) {
            let x0 = max(x(seg.lower), 0), x1 = min(x(seg.upper), w)
            guard x1 > x0 else { continue }
            let rect = NSRect(x: x0, y: 0, width: x1 - x0, height: bounds.height)
            color(for: seg.kind).setFill()
            rect.fill()
            if showSeparators {
                NSColor(calibratedWhite: 0, alpha: 0.5).setFill()
                NSRect(x: x0.rounded(), y: 0, width: 1, height: bounds.height).fill()
            }

            // Label: broadcast and CB by band name, the others by kind.
            let label = (seg.kind == .broadcast || seg.kind == .cb) ? seg.band : seg.kind.shortLabel
            let text = label as NSString
            let size = text.size(withAttributes: attributes)
            if size.width + 4 <= rect.width {
                text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: (bounds.height - size.height) / 2),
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
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: mx - 3, y: bounds.maxY))
                tick.line(to: NSPoint(x: mx + 3, y: bounds.maxY))
                tick.line(to: NSPoint(x: mx, y: bounds.maxY - 4))
                tick.close()
                tick.fill()
            }
        }
    }

    // MARK: Details on hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        toolTip = details(at: convert(event.locationInWindow, from: nil))
    }

    private func details(at p: NSPoint) -> String? {
        guard let g = geometry, g.span > 0, bounds.width > 0 else { return nil }
        let hz = g.frequency(atX: p.x, width: bounds.width)
        let hzPerPoint = Double(g.span) / Double(bounds.width)

        var lines: [String] = []
        // A marker within 4 points of the pointer.
        if let marker = plan.markers(from: hz - Int(4 * hzPerPoint), to: hz + Int(4 * hzPerPoint))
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

    // MARK: Tuning

    override func mouseDown(with event: NSEvent) {
        guard let g = geometry else { return }
        let p = convert(event.locationInWindow, from: nil)
        onTune?(g.frequency(atX: p.x, width: bounds.width))
    }

    override func scrollWheel(with event: NSEvent) {
        let steps = stepper.steps(for: event)
        if steps != 0 { onStep?(steps) }
    }
}
