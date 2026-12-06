import AppKit
import X6100Kit

/// Common look of the two AF scopes, as on the radio: black plot inside a
/// rounded grey frame. Every colour and size is adjustable in the XIB
/// (Attributes inspector).
class AFScopeBaseView: NSView {
    @IBInspectable var plotBackgroundColor: NSColor = .black { didSet { needsDisplay = true } }
    @IBInspectable var traceColor: NSColor = .systemGreen { didSet { needsDisplay = true } }
    @IBInspectable var traceWidth: CGFloat = 1.2 { didSet { needsDisplay = true } }
    @IBInspectable var gridColor: NSColor = NSColor(calibratedWhite: 0.25, alpha: 1) { didSet { needsDisplay = true } }
    @IBInspectable var frameColor: NSColor = NSColor(calibratedWhite: 0.63, alpha: 1) { didSet { needsDisplay = true } }
    @IBInspectable var frameWidth: CGFloat = 2 { didSet { needsDisplay = true } }
    @IBInspectable var cornerRadius: CGFloat = 6 { didSet { needsDisplay = true } }
    @IBInspectable var padding: CGFloat = 3 { didSet { needsDisplay = true } }

    override var isOpaque: Bool { false }

    /// Where the trace goes, inside the frame.
    var plotRect: NSRect { bounds.insetBy(dx: padding, dy: padding) }

    /// Points the analyzer should compute: one per point of width.
    var plotWidth: Int { max(Int(plotRect.width), 2) }

    override func draw(_ dirtyRect: NSRect) {
        let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: frameWidth / 2, dy: frameWidth / 2),
                                 xRadius: cornerRadius, yRadius: cornerRadius)
        NSGraphicsContext.saveGraphicsState()
        frame.addClip()
        plotBackgroundColor.setFill()
        bounds.fill()
        drawPlot(in: plotRect)
        NSGraphicsContext.restoreGraphicsState()

        frameColor.setStroke()
        frame.lineWidth = frameWidth
        frame.stroke()
    }

    /// Subclasses draw grid, trace and labels here (clipped to the frame).
    func drawPlot(in rect: NSRect) {}

    /// A polyline through `ys` (already in view coordinates), one point per
    /// horizontal point of `rect`.
    func tracePath(_ ys: [CGFloat], in rect: NSRect) -> NSBezierPath {
        let path = NSBezierPath()
        let n = ys.count
        guard n > 1 else { return path }
        for i in 0..<n {
            let p = NSPoint(x: rect.minX + CGFloat(i) * rect.width / CGFloat(n - 1), y: ys[i])
            if i == 0 { path.move(to: p) } else { path.line(to: p) }
        }
        return path
    }

    func dottedVerticalLine(at x: CGFloat, in rect: NSRect) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x.rounded() + 0.5, y: rect.minY))
        path.line(to: NSPoint(x: x.rounded() + 0.5, y: rect.maxY))
        path.lineWidth = 1
        path.setLineDash([1, 2], count: 2, phase: 0)
        gridColor.setStroke()
        path.stroke()
    }
}

/// Oscilloscope: 20 ms of audio, triggered and auto-scaled by AFAnalyzer.
final class AFOscilloscopeView: AFScopeBaseView {
    /// -1…1, fraction of the half height.
    var trace: [Float] = [] { didSet { needsDisplay = true } }

    override func drawPlot(in rect: NSRect) {
        // Zero line.
        let zero = NSBezierPath()
        zero.move(to: NSPoint(x: rect.minX, y: rect.midY.rounded() + 0.5))
        zero.line(to: NSPoint(x: rect.maxX, y: rect.midY.rounded() + 0.5))
        zero.lineWidth = 1
        gridColor.setStroke()
        zero.stroke()

        guard trace.count > 1 else { return }
        let half = rect.height / 2
        let path = tracePath(trace.map { rect.midY + CGFloat($0) * half }, in: rect)
        path.lineWidth = traceWidth
        path.lineJoinStyle = .round
        traceColor.setStroke()
        path.stroke()
    }
}

/// AF spectrum from 0 Hz to `axisTop`, with the radio's ticks and labels.
final class AFSpectrumView: AFScopeBaseView {
    @IBInspectable var filled: Bool = true { didSet { needsDisplay = true } }
    /// Fill gradient, bottom to top (like the radio's spectrum low/high).
    @IBInspectable var fillLowColor: NSColor = NSColor.systemGreen.withAlphaComponent(0.08) { didSet { needsDisplay = true } }
    @IBInspectable var fillHighColor: NSColor = NSColor.systemGreen.withAlphaComponent(0.55) { didSet { needsDisplay = true } }
    @IBInspectable var labelColor: NSColor = NSColor(calibratedWhite: 0.67, alpha: 1) { didSet { needsDisplay = true } }
    @IBInspectable var labelFontSize: CGFloat = 11 { didSet { needsDisplay = true } }

    /// 0…1 per point, from 0 Hz to `axisTop`.
    private(set) var values: [Float] = []
    private(set) var axisTop = AFAnalyzer.minimumAxisTop

    func update(values: [Float], axisTop: Int) {
        self.values = values
        self.axisTop = axisTop
        needsDisplay = true
    }

    func clear() {
        values = []
        needsDisplay = true
    }

    private func x(forHz hz: Int, in rect: NSRect) -> CGFloat {
        rect.minX + CGFloat(hz) / CGFloat(axisTop) * rect.width
    }

    override func drawPlot(in rect: NSRect) {
        for hz in AFAxis.ticks(top: axisTop) {
            dottedVerticalLine(at: x(forHz: hz, in: rect), in: rect)
        }

        if values.count > 1 {
            let ys = values.map { rect.minY + CGFloat($0) * rect.height }
            let line = tracePath(ys, in: rect)

            if filled, let area = line.copy() as? NSBezierPath,
               let gradient = NSGradient(starting: fillLowColor, ending: fillHighColor) {
                area.line(to: NSPoint(x: rect.maxX, y: rect.minY))
                area.line(to: NSPoint(x: rect.minX, y: rect.minY))
                area.close()
                gradient.draw(in: area, angle: 90)
            }
            line.lineWidth = traceWidth
            line.lineJoinStyle = .round
            traceColor.setStroke()
            line.stroke()
        }

        // Labels at the bottom, skipped near the edges as on the radio.
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: labelFontSize, weight: .regular),
            .foregroundColor: labelColor,
        ]
        for label in AFAxis.labels(top: axisTop) {
            let lx = x(forHz: label.hz, in: rect)
            guard lx - rect.minX >= 14, rect.maxX - lx >= 14 else { continue }
            let text = label.text as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: lx - size.width / 2, y: rect.minY + 1), withAttributes: attributes)
        }
    }
}
