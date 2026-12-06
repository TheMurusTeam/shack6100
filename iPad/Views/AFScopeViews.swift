import UIKit
import X6100Kit

/// The Mac's AF scopes for UIKit. Common look, as on the radio: black plot
/// inside a rounded grey frame; colours and sizes adjustable in the XIB.
class AFScopeBaseView: UIView {
    @IBInspectable var plotBackgroundColor: UIColor = .black { didSet { setNeedsDisplay() } }
    @IBInspectable var traceColor: UIColor = .systemGreen { didSet { setNeedsDisplay() } }
    @IBInspectable var traceWidth: CGFloat = 1.2 { didSet { setNeedsDisplay() } }
    @IBInspectable var gridColor: UIColor = UIColor(white: 0.25, alpha: 1) { didSet { setNeedsDisplay() } }
    @IBInspectable var frameColor: UIColor = UIColor(white: 0.63, alpha: 1) { didSet { setNeedsDisplay() } }
    @IBInspectable var frameWidth: CGFloat = 2 { didSet { setNeedsDisplay() } }
    @IBInspectable var cornerRadius: CGFloat = 6 { didSet { setNeedsDisplay() } }
    @IBInspectable var padding: CGFloat = 3 { didSet { setNeedsDisplay() } }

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
        backgroundColor = .clear
        contentMode = .redraw
    }

    /// Where the trace goes, inside the frame.
    var plotRect: CGRect { bounds.insetBy(dx: padding, dy: padding) }

    /// Points the analyzer should compute: one per point of width.
    var plotWidth: Int { max(Int(plotRect.width), 2) }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let frame = UIBezierPath(roundedRect: bounds.insetBy(dx: frameWidth / 2, dy: frameWidth / 2),
                                 cornerRadius: cornerRadius)
        ctx.saveGState()
        frame.addClip()
        plotBackgroundColor.setFill()
        ctx.fill(bounds)
        drawPlot(in: plotRect, ctx)
        ctx.restoreGState()

        frameColor.setStroke()
        frame.lineWidth = frameWidth
        frame.stroke()
    }

    /// Subclasses draw grid, trace and labels here (clipped to the frame).
    func drawPlot(in rect: CGRect, _ ctx: CGContext) {}

    /// A polyline through `ys` (view coordinates), spread over `rect`.
    func tracePath(_ ys: [CGFloat], in rect: CGRect) -> UIBezierPath {
        let path = UIBezierPath()
        let n = ys.count
        guard n > 1 else { return path }
        for i in 0..<n {
            let p = CGPoint(x: rect.minX + CGFloat(i) * rect.width / CGFloat(n - 1), y: ys[i])
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }

    func dottedVerticalLine(at x: CGFloat, in rect: CGRect) {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: x.rounded() + 0.5, y: rect.minY))
        path.addLine(to: CGPoint(x: x.rounded() + 0.5, y: rect.maxY))
        path.lineWidth = 1
        path.setLineDash([1, 2], count: 2, phase: 0)
        gridColor.setStroke()
        path.stroke()
    }
}

/// Oscilloscope: 20 ms of audio, triggered and auto-scaled by AFAnalyzer.
final class AFOscilloscopeView: AFScopeBaseView {
    /// -1…1, fraction of the half height.
    var trace: [Float] = [] { didSet { setNeedsDisplay() } }

    override func drawPlot(in rect: CGRect, _ ctx: CGContext) {
        let zero = UIBezierPath()
        zero.move(to: CGPoint(x: rect.minX, y: rect.midY.rounded() + 0.5))
        zero.addLine(to: CGPoint(x: rect.maxX, y: rect.midY.rounded() + 0.5))
        zero.lineWidth = 1
        gridColor.setStroke()
        zero.stroke()

        guard trace.count > 1 else { return }
        let half = rect.height / 2
        let path = tracePath(trace.map { rect.midY - CGFloat($0) * half }, in: rect)
        path.lineWidth = traceWidth
        path.lineJoinStyle = .round
        traceColor.setStroke()
        path.stroke()
    }
}

/// AF spectrum from 0 Hz to `axisTop`, with the radio's ticks and labels.
final class AFSpectrumView: AFScopeBaseView {
    @IBInspectable var filled: Bool = true { didSet { setNeedsDisplay() } }
    /// Fill gradient, bottom to top.
    @IBInspectable var fillLowColor: UIColor = UIColor.systemGreen.withAlphaComponent(0.08) { didSet { setNeedsDisplay() } }
    @IBInspectable var fillHighColor: UIColor = UIColor.systemGreen.withAlphaComponent(0.55) { didSet { setNeedsDisplay() } }
    @IBInspectable var labelColor: UIColor = UIColor(white: 0.67, alpha: 1) { didSet { setNeedsDisplay() } }
    @IBInspectable var labelFontSize: CGFloat = 11 { didSet { setNeedsDisplay() } }

    /// 0…1 per point, from 0 Hz to `axisTop`.
    private(set) var values: [Float] = []
    private(set) var axisTop = AFAnalyzer.minimumAxisTop

    func update(values: [Float], axisTop: Int) {
        self.values = values
        self.axisTop = axisTop
        setNeedsDisplay()
    }

    func clear() {
        values = []
        setNeedsDisplay()
    }

    private func x(forHz hz: Int, in rect: CGRect) -> CGFloat {
        rect.minX + CGFloat(hz) / CGFloat(axisTop) * rect.width
    }

    override func drawPlot(in rect: CGRect, _ ctx: CGContext) {
        for hz in AFAxis.ticks(top: axisTop) {
            dottedVerticalLine(at: x(forHz: hz, in: rect), in: rect)
        }

        if values.count > 1 {
            let ys = values.map { rect.maxY - CGFloat($0) * rect.height }
            let line = tracePath(ys, in: rect)

            if filled, let area = line.copy() as? UIBezierPath,
               let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: [fillLowColor.cgColor, fillHighColor.cgColor] as CFArray,
                                         locations: [0, 1]) {
                area.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                area.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                area.close()
                ctx.saveGState()
                area.addClip()
                ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
                ctx.restoreGState()
            }
            line.lineWidth = traceWidth
            line.lineJoinStyle = .round
            traceColor.setStroke()
            line.stroke()
        }

        // Labels at the bottom, skipped near the edges as on the radio.
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: labelFontSize, weight: .regular),
            .foregroundColor: labelColor,
        ]
        for label in AFAxis.labels(top: axisTop) {
            let lx = x(forHz: label.hz, in: rect)
            guard lx - rect.minX >= 14, rect.maxX - lx >= 14 else { continue }
            let text = label.text as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: lx - size.width / 2, y: rect.maxY - size.height - 1), withAttributes: attributes)
        }
    }
}
