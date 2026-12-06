import UIKit
import ShackCore
import X6100Kit

/// Spectrum line of the latest scope frame, with a frequency grid, the RX
/// filter band, the dial marker and the zoom: the Mac's SpectrumView for
/// UIKit (the data is ShackCore's SpectrumTrace). Touch is handled by
/// ScopeViewController.
final class ScopeSpectrumView: UIView {
    var markerFrequency: Int? { didSet { if markerFrequency != oldValue { setNeedsDisplay() } } }
    /// Frequencies an app marks (the DSC tones): thin dashed lines.
    var toneMarkers: [Int] = [] { didSet { if toneMarkers != oldValue { setNeedsDisplay() } } }
    /// Radio frequencies the RX filter lets through, drawn as a band.
    var filterRange: ClosedRange<Int>? { didSet { if filterRange != oldValue { setNeedsDisplay() } } }

    // Style, adjustable in the XIB (Attributes inspector).
    @IBInspectable var plotBackgroundColor: UIColor = UIColor(white: 0.07, alpha: 1) { didSet { setNeedsDisplay() } }
    @IBInspectable var traceColor: UIColor = .systemGreen { didSet { setNeedsDisplay() } }
    @IBInspectable var traceWidth: CGFloat = 1.2 { didSet { setNeedsDisplay() } }
    @IBInspectable var fillOpacity: CGFloat = 0.22 { didSet { setNeedsDisplay() } }
    @IBInspectable var markerColor: UIColor = UIColor.systemRed.withAlphaComponent(0.9) { didSet { setNeedsDisplay() } }
    @IBInspectable var toneMarkerColor: UIColor = UIColor.systemYellow.withAlphaComponent(0.8) { didSet { setNeedsDisplay() } }
    @IBInspectable var filterColor: UIColor = UIColor(white: 1, alpha: 0.16) { didSet { setNeedsDisplay() } }
    @IBInspectable var gridColor: UIColor = UIColor(white: 1, alpha: 0.12) { didSet { setNeedsDisplay() } }
    @IBInspectable var labelColor: UIColor = UIColor(white: 1, alpha: 0.55) { didSet { setNeedsDisplay() } }

    /// The latest frame's span.
    var geometry: ScopeGeometry? { trace.geometry }
    /// Hz the frame is drawn shifted by: a tune the frames do not show yet
    /// (ScopeViewController.updateShift). Grid, labels, filter and markers
    /// are drawn for the span shifted; the trace moves with the band.
    var displayOffset = 0 { didSet { if displayOffset != oldValue { setNeedsDisplay() } } }
    /// The span drawn: the frame's, shifted by `displayOffset`.
    var displayGeometry: ScopeGeometry? {
        geometry.map { ScopeGeometry(lower: $0.lower + displayOffset, upper: $0.upper + displayOffset) }
    }
    private var trace = SpectrumTrace()
    /// The frequency labels, above the plot.
    private let labelHeight: CGFloat = 18

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        isOpaque = true
        contentMode = .redraw
    }

    func show(_ frame: ScopeFrame) {
        trace.add(frame)
        setNeedsDisplay()
    }

    func clear() {
        trace.clear()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        plotBackgroundColor.setFill()
        ctx.fill(bounds)
        guard let g = displayGeometry, g.span > 0, !trace.values.isEmpty else { return }

        let w = bounds.width
        // The trace: where the frame's bins are in the span drawn.
        let traceShift = -CGFloat(displayOffset) / CGFloat(g.span) * w
        let top = labelHeight
        let plotHeight = bounds.height - labelHeight
        let bottom = top + plotHeight
        /// Height of a level 0...1 (UIKit: y grows downwards).
        func y(_ level: CGFloat) -> CGFloat { top + plotHeight * (1 - level) }

        // RX filter, under everything else.
        if let r = filterRange, let band = g.band(r, width: w) {
            filterColor.setFill()
            ctx.fill(CGRect(x: band.lowerBound, y: top, width: band.upperBound - band.lowerBound, height: plotHeight))
        }

        // Horizontal level lines.
        gridColor.setStroke()
        for level in [0.25, 0.5, 0.75] {
            let ly = y(CGFloat(level)).rounded() + 0.5
            stroke(ctx, from: CGPoint(x: 0, y: ly), to: CGPoint(x: w, y: ly))
        }

        // Vertical grid with frequency labels.
        let step = ScopeGeometry.niceStep(Double(g.span) / 8)
        let labelAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: labelColor,
        ]
        var f = (Double(g.lower) / step).rounded(.up) * step
        while f <= Double(g.upper) {
            if let x = g.x(for: Int(f), width: w) {
                gridColor.setStroke()
                let lx = x.rounded() + 0.5
                stroke(ctx, from: CGPoint(x: lx, y: top), to: CGPoint(x: lx, y: bottom))
                let label = String(format: "%.3f", f / 1_000_000) as NSString
                let size = label.size(withAttributes: labelAttributes)
                label.draw(at: CGPoint(x: x - size.width / 2, y: (labelHeight - size.height) / 2),
                           withAttributes: labelAttributes)
            }
            f += step
        }

        // Trace.
        let values = trace.values
        let n = values.count
        let line = UIBezierPath()
        for i in 0..<n {
            let x = (CGFloat(i) + 0.5) / CGFloat(n) * w + traceShift
            let p = CGPoint(x: x, y: y(CGFloat(values[i]) / CGFloat(ScopeFrame.maxValue)))
            if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
        }
        if let fill = line.copy() as? UIBezierPath {
            fill.addLine(to: CGPoint(x: w + traceShift, y: bottom))
            fill.addLine(to: CGPoint(x: traceShift, y: bottom))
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
            let p = UIBezierPath()
            p.move(to: CGPoint(x: x.rounded() + 0.5, y: top))
            p.addLine(to: CGPoint(x: x.rounded() + 0.5, y: bottom))
            p.lineWidth = 1
            p.setLineDash([3, 3], count: 2, phase: 0)
            p.stroke()
        }

        // Dial marker.
        if let m = markerFrequency, let x = g.x(for: m, width: w) {
            markerColor.setStroke()
            let mx = x.rounded() + 0.5
            stroke(ctx, from: CGPoint(x: mx, y: top), to: CGPoint(x: mx, y: bottom))
        }

        // Zoom, top right of the plot.
        if let zoom = trace.zoom {
            let text = "×\(zoom)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: labelColor,
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: w - size.width - 8, y: top + 4), withAttributes: attributes)
        }
    }

    private func stroke(_ ctx: CGContext, from a: CGPoint, to b: CGPoint) {
        ctx.setLineWidth(1)
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.strokePath()
    }
}
