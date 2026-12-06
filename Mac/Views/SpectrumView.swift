import AppKit
import ShackCore
import X6100Kit

/// Spectrum line of the latest scope frame, with a frequency grid, the RX
/// filter band and the dial marker. Click to tune, scroll or arrow keys to
/// step.
final class SpectrumView: NSView {
    var onTune: ((Int) -> Void)?
    var onStep: ((Int) -> Void)?
    var markerFrequency: Int? { didSet { if markerFrequency != oldValue { needsDisplay = true } } }
    /// Frequencies an app marks (the DSC tones): thin dashed lines.
    var toneMarkers: [Int] = [] { didSet { if toneMarkers != oldValue { needsDisplay = true } } }
    /// Radio frequencies the RX filter lets through, drawn as a band.
    var filterRange: ClosedRange<Int>? { didSet { if filterRange != oldValue { needsDisplay = true } } }

    // Style, adjustable in the XIB (Attributes inspector).
    @IBInspectable var plotBackgroundColor: NSColor = NSColor(calibratedWhite: 0.07, alpha: 1) { didSet { needsDisplay = true } }
    @IBInspectable var traceColor: NSColor = .systemGreen { didSet { needsDisplay = true } }
    @IBInspectable var traceWidth: CGFloat = 1.2 { didSet { needsDisplay = true } }
    @IBInspectable var fillOpacity: CGFloat = 0.22 { didSet { needsDisplay = true } }
    @IBInspectable var markerColor: NSColor = NSColor.systemRed.withAlphaComponent(0.9) { didSet { needsDisplay = true } }
    @IBInspectable var toneMarkerColor: NSColor = NSColor.systemYellow.withAlphaComponent(0.8) { didSet { needsDisplay = true } }
    /// RX filter band; the radio draws it in its mark colour at 40%.
    @IBInspectable var filterColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.16) { didSet { needsDisplay = true } }
    @IBInspectable var gridColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.12) { didSet { needsDisplay = true } }
    @IBInspectable var labelColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.55) { didSet { needsDisplay = true } }

    var geometry: ScopeGeometry? { trace.geometry }
    /// The latest frames, lightly smoothed (ShackCore).
    private var trace = SpectrumTrace()
    private var stepper = ScrollStepper()
    private let labelHeight: CGFloat = 16

    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func show(_ frame: ScopeFrame) {
        trace.add(frame)
        needsDisplay = true
    }

    func clear() {
        trace.clear()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        plotBackgroundColor.setFill()
        bounds.fill()
        guard let g = geometry, g.span > 0, !trace.values.isEmpty else { return }

        let w = bounds.width
        let plotHeight = bounds.height - labelHeight

        // RX filter, under everything else.
        if let r = filterRange, let band = g.band(r, width: w) {
            filterColor.setFill()
            NSRect(x: band.lowerBound, y: 0, width: band.upperBound - band.lowerBound, height: plotHeight).fill()
        }

        // Horizontal level lines.
        gridColor.setStroke()
        for level in [0.25, 0.5, 0.75] {
            let y = CGFloat(level) * plotHeight
            strokeLine(from: NSPoint(x: 0, y: y), to: NSPoint(x: w, y: y))
        }

        // Vertical grid with frequency labels.
        let step = ScopeGeometry.niceStep(Double(g.span) / 8)
        let labelAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: labelColor,
        ]
        var f = (Double(g.lower) / step).rounded(.up) * step
        while f <= Double(g.upper) {
            if let x = g.x(for: Int(f), width: w) {
                gridColor.setStroke()
                strokeLine(from: NSPoint(x: x, y: 0), to: NSPoint(x: x, y: plotHeight))
                let label = String(format: "%.3f", f / 1_000_000) as NSString
                let size = label.size(withAttributes: labelAttributes)
                label.draw(at: NSPoint(x: x - size.width / 2, y: plotHeight + 2), withAttributes: labelAttributes)
            }
            f += step
        }

        // Trace.
        let values = trace.values
        let n = values.count
        let line = NSBezierPath()
        for i in 0..<n {
            let x = (CGFloat(i) + 0.5) / CGFloat(n) * w
            let y = CGFloat(values[i]) / CGFloat(ScopeFrame.maxValue) * plotHeight
            if i == 0 { line.move(to: NSPoint(x: x, y: y)) } else { line.line(to: NSPoint(x: x, y: y)) }
        }
        if let fill = line.copy() as? NSBezierPath {
            fill.line(to: NSPoint(x: w, y: 0))
            fill.line(to: NSPoint(x: 0, y: 0))
            fill.close()
            traceColor.withAlphaComponent(fillOpacity).setFill()
            fill.fill()
        }
        traceColor.setStroke()
        line.lineWidth = traceWidth
        line.stroke()

        // An app's tone markers.
        for t in toneMarkers {
            guard let x = g.x(for: t, width: w) else { continue }
            toneMarkerColor.setStroke()
            let p = NSBezierPath()
            p.move(to: NSPoint(x: x.rounded() + 0.5, y: 0))
            p.line(to: NSPoint(x: x.rounded() + 0.5, y: plotHeight))
            p.lineWidth = 1
            p.setLineDash([3, 3], count: 2, phase: 0)
            p.stroke()
        }

        // Dial marker.
        if let m = markerFrequency, let x = g.x(for: m, width: w) {
            markerColor.setStroke()
            strokeLine(from: NSPoint(x: x, y: 0), to: NSPoint(x: x, y: plotHeight))
        }
    }

    private func strokeLine(from a: NSPoint, to b: NSPoint) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: a.x.rounded() + 0.5, y: a.y))
        p.line(to: NSPoint(x: b.x.rounded() + 0.5, y: b.y))
        p.lineWidth = 1
        p.stroke()
    }

    // MARK: Input

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let g = geometry else { return }
        let p = convert(event.locationInWindow, from: nil)
        onTune?(g.frequency(atX: p.x, width: bounds.width))
    }

    override func scrollWheel(with event: NSEvent) {
        let steps = stepper.steps(for: event)
        if steps != 0 { onStep?(steps) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow?: onStep?(-1)
        case .rightArrow?: onStep?(1)
        default: super.keyDown(with: event)
        }
    }
}
