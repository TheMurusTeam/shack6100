import UIKit
import X6100Kit

/// The Mac's filter display for UIKit (drawn y-up, as on the Mac): the
/// passband as a trapezoid ("cage") on a kHz scale, with a vertical line at
/// zero (the dial; in CW the pitch). USB/USB-D/CW above zero, LSB/LSB-D/
/// CW-R mirrored below it, AM/NFM on both sides.
///
/// Behind the cage, the radio's RF spectrum around the dial (`showSpectrum`):
/// blue inside the passband, grey outside. The manual notch cuts the cage
/// down to the base as an arrow, as on the radio (on, not AUTO, not AM/NFM).
///
/// `isEditable` says whether the filter can be changed now (colours: dimmer
/// when not). `takesTouches`: the edges can be dragged with a finger (in
/// SSB/data the whole passband too, by dragging inside it), and the notch
/// moved when `isNotchEditable`. Off, the view only shows (PHONE's preview).
final class FilterShapeView: YUpView {
    var onChange: ((FilterEdges) -> Void)?
    var onNotchChange: ((Int) -> Void)?

    /// The radio's notch. Ignored while the user is dragging it.
    var notch: NotchState? {
        get { shownNotch }
        set {
            guard drag?.handle != .notch, newValue != shownNotch else { return }
            shownNotch = newValue
            setNeedsDisplay()
        }
    }
    var isNotchEditable = false

    var mode: OperatingMode? { didSet { if mode != oldValue { refit(); scaleReset = true; setNeedsDisplay() } } }
    var cwPitch: Int? { didSet { if cwPitch != oldValue { setNeedsDisplay() } } }
    var isEditable = false { didSet { if isEditable != oldValue { setNeedsDisplay() } } }
    /// Dragging with a finger (the filter popover); off in the preview.
    @IBInspectable var takesTouches: Bool = false
    /// Dial frequency (Hz), to place the RF spectrum.
    var dial: Int? { didSet { if dial != oldValue { setNeedsDisplay() } } }

    /// The radio's filter. Ignored while the user is dragging.
    var edges: FilterEdges? {
        get { shown }
        set {
            guard drag == nil, newValue != shown else { return }
            shown = newValue
            refit()
            setNeedsDisplay()
        }
    }

    // Style (Attributes inspector).
    @IBInspectable var plotBackgroundColor: UIColor? { didSet { setNeedsDisplay() } }
    @IBInspectable var spectrumInsideColor: UIColor = .systemCyan { didSet { setNeedsDisplay() } }
    @IBInspectable var spectrumOutsideColor: UIColor = .systemGray { didSet { setNeedsDisplay() } }
    @IBInspectable var spectrumFillOpacity: CGFloat = 0.35 { didSet { setNeedsDisplay() } }
    @IBInspectable var cageFillColor: UIColor = UIColor.systemTeal.withAlphaComponent(0.15) { didSet { setNeedsDisplay() } }
    @IBInspectable var cageStrokeColor: UIColor = .systemTeal { didSet { setNeedsDisplay() } }
    @IBInspectable var zeroLineColor: UIColor = UIColor.systemRed.withAlphaComponent(0.9) { didSet { setNeedsDisplay() } }
    @IBInspectable var scaleColor: UIColor = UIColor(white: 1, alpha: 0.35) { didSet { setNeedsDisplay() } }
    @IBInspectable var labelColor: UIColor = UIColor(white: 1, alpha: 0.85) { didSet { setNeedsDisplay() } }
    @IBInspectable var disabledColor: UIColor = UIColor(white: 1, alpha: 0.35) { didSet { setNeedsDisplay() } }
    @IBInspectable var labelFontSize: CGFloat = 11 { didSet { setNeedsDisplay() } }
    /// A rounded frame around it, like the AF scopes' (PHONE's preview);
    /// the drawing moves inside it.
    @IBInspectable var framed: Bool = false { didSet { setNeedsDisplay() } }
    @IBInspectable var frameColor: UIColor = UIColor(white: 0.63, alpha: 1) { didSet { setNeedsDisplay() } }
    @IBInspectable var frameWidth: CGFloat = 2 { didSet { setNeedsDisplay() } }
    @IBInspectable var cornerRadius: CGFloat = 6 { didSet { setNeedsDisplay() } }
    @IBInspectable var scaleFontSize: CGFloat = 9 { didSet { setNeedsDisplay() } }

    private var shown: FilterEdges?
    private var shownNotch: NotchState?

    // RF spectrum: smoothed scope bins and the vertical scale.
    private var scopeValues: [Float] = []
    private var scopeLower = 0
    private var scopeUpper = 0
    private var scaleFloor: Float = 0
    private var scaleTop: Float = 0
    private var scaleReset = true
    private static let smoothing: Float = 0.5
    private static let scaleFollow: Float = 0.05
    private static let minimumRange: Float = 30
    /// Top of the scale in Hz; changes only when not dragging.
    private var axisTop = 3000

    private enum Handle { case low, high, shift, width, notch }
    private struct Drag {
        var handle: Handle
        var startAudio: Int
        var startEdges: FilterEdges
    }
    private var drag: Drag?
    /// How near an edge a finger must land to take it (points).
    private static let grab: CGFloat = 16

    private var group: FilterGroup? { mode.map(FilterGroup.init) }

    // MARK: Geometry (y up)

    /// Where it draws: the view, or inside the frame.
    private var area: CGRect { framed ? bounds.insetBy(dx: frameWidth + 3, dy: frameWidth + 3) : bounds }

    private var captionHeight: CGFloat { labelFontSize + 6 }
    private var scaleHeight: CGFloat { scaleFontSize + 5 }

    private var plot: CGRect {
        CGRect(x: area.minX + 4, y: area.minY + scaleHeight,
               width: max(area.width - 8, 1), height: max(area.height - scaleHeight - captionHeight, 1))
    }

    private var axis: ClosedRange<Int> {
        switch mode {
        case .lsb?, .lsbData?, .cwr?: return -axisTop...0
        case .am?, .nfm?: return -axisTop...axisTop
        default: return 0...axisTop
        }
    }

    private func x(_ signed: Int) -> CGFloat {
        let a = axis, p = plot
        return p.minX + CGFloat(Double(signed - a.lowerBound) / Double(a.upperBound - a.lowerBound)) * p.width
    }

    private func signed(atX px: CGFloat) -> Int {
        let a = axis, p = plot
        let fraction = Double((px - p.minX) / p.width)
        return a.lowerBound + Int((fraction * Double(a.upperBound - a.lowerBound)).rounded())
    }

    private func audio(atX px: CGFloat) -> Int {
        let s = signed(atX: px)
        switch mode {
        case .lsb?, .lsbData?, .cwr?: return -s
        case .am?, .nfm?: return abs(s)
        default: return s
        }
    }

    private func cage(_ e: FilterEdges) -> ClosedRange<CGFloat>? {
        guard let mode else { return nil }
        let r = e.radioRange(dial: 0, mode: mode, pitch: 0)
        return x(r.lowerBound)...x(r.upperBound)
    }

    private var notchSpan: ClosedRange<CGFloat>? {
        guard let n = shownNotch, n.isShown(in: mode) else { return nil }
        let mirrored = mode == .lsb || mode == .lsbData || mode == .cwr
        let a = n.audioRange
        let xs = mirrored ? [x(-a.upperBound), x(-a.lowerBound)] : [x(a.lowerBound), x(a.upperBound)]
        let mid = (xs[0] + xs[1]) / 2, half = max((xs[1] - xs[0]) / 2, 1.5)
        return (mid - half)...(mid + half)
    }

    /// The notch's opening at the top of the cage, Hz (an arrow down to its
    /// real width at the base), as on the radio.
    static let notchTopHz = 300

    private var notchTop: ClosedRange<CGFloat>? {
        guard let n = notchSpan else { return nil }
        let half = max(abs(x(Self.notchTopHz / 2) - x(0)), (n.upperBound - n.lowerBound) / 2)
        let mid = (n.lowerBound + n.upperBound) / 2
        return (mid - half)...(mid + half)
    }

    private func refit() {
        guard drag == nil, let group else { return }
        let minimum = group == .cw ? 1500 : 3000
        let need = (shown?.high ?? 0) + max(200, (shown?.high ?? 0) / 10)
        axisTop = [1500, 2000, 3000, 4000, 5000, 6000, 7000].first { $0 >= max(need, minimum) } ?? 7000
    }

    // MARK: Spectrum

    func showSpectrum(_ frame: ScopeFrame) {
        let n = frame.values.count
        guard n > 1, frame.span > 0 else { return }
        if n != scopeValues.count || frame.lowerEdge != scopeLower || frame.upperEdge != scopeUpper {
            scopeValues = frame.values.map(Float.init)
            scopeLower = frame.lowerEdge
            scopeUpper = frame.upperEdge
        } else {
            for i in 0..<n {
                scopeValues[i] += (Float(frame.values[i]) - scopeValues[i]) * Self.smoothing
            }
        }
        updateScale()
        setNeedsDisplay()
    }

    func clearSpectrum() {
        scopeValues = []
        scaleReset = true
        setNeedsDisplay()
    }

    private func scopeValue(at f: Double) -> Float? {
        let n = scopeValues.count
        guard n > 1, scopeUpper > scopeLower else { return nil }
        let pos = (f - Double(scopeLower)) / Double(scopeUpper - scopeLower) * Double(n) - 0.5
        guard pos >= 0, pos <= Double(n - 1) else { return nil }
        let i = Int(pos), t = Float(pos - Double(i))
        let a = scopeValues[i], b = scopeValues[min(i + 1, n - 1)]
        return a + (b - a) * t
    }

    private var dialAudioOffset: Int {
        guard group == .cw, let pitch = cwPitch else { return 0 }
        return mode == .cwr ? -pitch : pitch
    }

    private func updateScale() {
        guard let dial else { return }
        let a = axis
        var lo = Float.greatestFiniteMagnitude, hi: Float = 0
        let samples = 64
        for k in 0...samples {
            let s = Double(a.lowerBound) + Double(a.upperBound - a.lowerBound) * Double(k) / Double(samples)
            guard let v = scopeValue(at: Double(dial) + s - Double(dialAudioOffset)) else { continue }
            lo = min(lo, v)
            hi = max(hi, v)
        }
        guard hi >= lo else { return }
        if scaleReset {
            scaleFloor = lo
            scaleTop = hi
            scaleReset = false
        } else {
            scaleFloor = lo < scaleFloor ? lo : scaleFloor + (lo - scaleFloor) * Self.scaleFollow
            scaleTop = hi > scaleTop ? hi : scaleTop + (hi - scaleTop) * Self.scaleFollow
        }
        scaleTop = max(scaleTop, scaleFloor + Self.minimumRange)
    }

    private func spectrumPath(in p: CGRect) -> UIBezierPath? {
        guard let dial, !scopeValues.isEmpty else { return nil }
        let a = axis
        let range = CGFloat(scaleTop - scaleFloor)
        guard range > 0 else { return nil }
        let path = UIBezierPath()
        var started = false
        let columns = Int(p.width.rounded(.up))
        for c in 0...columns {
            let px = p.minX + CGFloat(c)
            let s = Double(a.lowerBound) + Double(a.upperBound - a.lowerBound) * Double((px - p.minX) / p.width)
            guard let v = scopeValue(at: Double(dial) + s - Double(dialAudioOffset)) else { continue }
            let level = min(max(CGFloat(v - scaleFloor) / range, 0), 1)
            let pt = CGPoint(x: px, y: p.minY + level * (p.height - 3))
            if started { path.addLine(to: pt) } else { path.move(to: pt); started = true }
        }
        return started ? path : nil
    }

    private func drawSpectrum(in p: CGRect, cage: UIBezierPath?, _ ctx: CGContext) {
        guard let line = spectrumPath(in: p), let fill = line.copy() as? UIBezierPath else { return }
        fill.addLine(to: CGPoint(x: line.currentPoint.x, y: p.minY))
        fill.addLine(to: CGPoint(x: line.bounds.minX, y: p.minY))
        fill.close()
        line.lineWidth = 1

        func paint(_ color: UIColor) {
            color.withAlphaComponent(spectrumFillOpacity).setFill()
            fill.fill()
            color.setStroke()
            line.stroke()
        }

        // Outside the cage: grey.
        ctx.saveGState()
        let outside = UIBezierPath(rect: bounds)
        if let cage { outside.append(cage) }
        outside.usesEvenOddFillRule = true
        outside.addClip()
        paint(spectrumOutsideColor)
        ctx.restoreGState()

        // Inside: blue.
        if let cage {
            ctx.saveGState()
            cage.addClip()
            paint(spectrumInsideColor)
            ctx.restoreGState()
        }
    }

    // MARK: Drawing

    override func drawYUp(_ ctx: CGContext) {
        if framed {
            // The frame, as the AF scopes': drawn last over the edges, so
            // the plot is clipped to the inside here.
            let shape = UIBezierPath(roundedRect: bounds.insetBy(dx: frameWidth / 2, dy: frameWidth / 2),
                                     cornerRadius: cornerRadius)
            (plotBackgroundColor ?? .black).setFill()
            shape.fill()
            defer {
                frameColor.setStroke()
                shape.lineWidth = frameWidth
                shape.stroke()
            }
            ctx.saveGState()
            shape.addClip()
            defer { ctx.restoreGState() }
            drawContent(ctx)
            return
        }
        if let plotBackgroundColor {
            plotBackgroundColor.setFill()
            ctx.fill(area)
        }
        drawContent(ctx)
    }

    private func drawContent(_ ctx: CGContext) {
        let p = plot
        guard let mode, let group else { return }
        let enabled = isEditable

        // Scale: ticks every kHz (500 Hz on short scales), labels in kHz.
        let tick = axisTop <= 2000 ? 500 : 1000
        let scaleFont = UIFont.monospacedDigitSystemFont(ofSize: scaleFontSize, weight: .regular)
        scaleColor.setStroke()
        let baseline = UIBezierPath()
        baseline.move(to: CGPoint(x: p.minX, y: p.minY + 0.5))
        baseline.addLine(to: CGPoint(x: p.maxX, y: p.minY + 0.5))
        baseline.lineWidth = 1
        baseline.stroke()
        var s = (axis.lowerBound / tick) * tick
        while s <= axis.upperBound {
            let tx = x(s).rounded() + 0.5
            let mark = UIBezierPath()
            mark.move(to: CGPoint(x: tx, y: p.minY))
            mark.addLine(to: CGPoint(x: tx, y: p.minY - 3))
            mark.lineWidth = 1
            mark.stroke()
            if s != 0 {
                let label = tick == 500 && abs(s) % 1000 != 0 ? String(format: "%.1f", Double(abs(s)) / 1000) : "\(abs(s) / 1000)"
                let w = (label as NSString).size(withAttributes: [.font: scaleFont]).width
                let lx = min(max(tx - w / 2, area.minX), area.maxX - w)
                text(label, at: CGPoint(x: lx, y: area.minY), font: scaleFont, color: scaleColor)
            }
            s += tick
        }

        // Cage, with the RF spectrum between its fill and its outline.
        var shape: UIBezierPath?
        if let e = shown, let c = cage(e) {
            let top = p.maxY - 1
            let skirt = min(6, (c.upperBound - c.lowerBound) / 4)
            let path = UIBezierPath()
            path.move(to: CGPoint(x: c.lowerBound, y: p.minY))
            path.addLine(to: CGPoint(x: c.lowerBound + skirt, y: top))
            // The notch cuts the profile down to the base, as an arrow.
            if let n = notchSpan, let t = notchTop {
                let lo = c.lowerBound + skirt, hi = c.upperBound - skirt
                let a = max(t.lowerBound, lo), b = min(t.upperBound, hi)
                let a0 = min(max(n.lowerBound, lo), hi), b0 = max(min(n.upperBound, hi), lo)
                if a < b {
                    path.addLine(to: CGPoint(x: a, y: top))
                    path.addLine(to: CGPoint(x: a0, y: p.minY))
                    path.addLine(to: CGPoint(x: b0, y: p.minY))
                    path.addLine(to: CGPoint(x: b, y: top))
                }
            }
            path.addLine(to: CGPoint(x: c.upperBound - skirt, y: top))
            path.addLine(to: CGPoint(x: c.upperBound, y: p.minY))
            path.close()
            (enabled ? cageFillColor : cageFillColor.withAlphaComponent(cageFillColor.cgColor.alpha * 0.5)).setFill()
            path.fill()
            shape = path
        }
        drawSpectrum(in: p, cage: shape, ctx)
        if let shape {
            (enabled ? cageStrokeColor : disabledColor).setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
        }

        // The dial: zero, in CW the pitch.
        let zx = x(dialAudioOffset).rounded() + 0.5
        let zero = UIBezierPath()
        zero.move(to: CGPoint(x: zx, y: p.minY))
        zero.addLine(to: CGPoint(x: zx, y: area.maxY - captionHeight + 2))
        zero.lineWidth = 1
        zeroLineColor.setStroke()
        zero.stroke()

        // Caption: the edges, or the width.
        if let e = shown {
            let approx = e.isExact ? "" : "≈ "
            let caption = group.hasTwoEdges ? "\(approx)\(e.low) – \(e.high)" : "\(approx)BW \(e.width)"
            text(caption, at: CGPoint(x: area.midX, y: area.maxY - captionHeight + 1),
                 font: .monospacedDigitSystemFont(ofSize: labelFontSize, weight: .medium),
                 color: enabled ? labelColor : disabledColor, centered: true)
        }
    }

    // MARK: Touch

    private func handle(atX px: CGFloat) -> Handle? {
        guard let group, let mode, let e = shown, let c = cage(e) else { return nil }
        let nearLeft = abs(px - c.lowerBound) <= Self.grab
        let nearRight = abs(px - c.upperBound) <= Self.grab
        // Both edges in reach (a narrow filter): the nearer one.
        let left = nearLeft && (!nearRight || abs(px - c.lowerBound) <= abs(px - c.upperBound))
        guard group.hasTwoEdges else { return nearLeft || nearRight ? .width : nil }
        let mirrored = mode == .lsb || mode == .lsbData
        if nearLeft || nearRight {
            return left ? (mirrored ? .high : .low) : (mirrored ? .low : .high)
        }
        if px > c.lowerBound, px < c.upperBound { return .shift }
        return nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard takesTouches, let t = touches.first else { return super.touchesBegan(touches, with: event) }
        let px = t.location(in: self).x
        // The notch first: it sits inside the cage, over the "move" area.
        if isNotchEditable, let n = notchTop, px >= n.lowerBound - 8, px <= n.upperBound + 8 {
            drag = Drag(handle: .notch, startAudio: audio(atX: px), startEdges: shown ?? FilterEdges(low: 0, high: 1))
            return
        }
        guard isEditable, let e = shown, let h = handle(atX: px) else { return }
        drag = Drag(handle: h, startAudio: audio(atX: px), startEdges: e)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let d = drag, let t = touches.first else { return super.touchesMoved(touches, with: event) }
        let px = t.location(in: self).x
        if d.handle == .notch {
            guard var n = shownNotch else { return }
            let center = NotchState.snapCenter(audio(atX: px))
            guard center != n.center else { return }
            n.center = center
            shownNotch = n
            setNeedsDisplay()
            onNotchChange?(center)
            return
        }
        guard let group else { return }
        let f = snap(audio(atX: px), group)
        let s = d.startEdges
        let minWidth = group.widthRange.lowerBound
        let new: FilterEdges
        switch d.handle {
        case .low:
            new = FilterEdges(low: min(max(f, 0), s.high - minWidth), high: s.high)
        case .high:
            new = FilterEdges(low: s.low, high: min(max(f, s.low + minWidth), 6000))
        case .shift:
            let delta = snap(f - snap(d.startAudio, group), group)
            let moved = min(max(delta, -s.low), 6000 - s.high)
            new = FilterEdges(low: s.low + moved, high: s.high + moved)
        case .notch:
            return
        case .width:
            let width = group == .cw ? 2 * abs(f - (cwPitch ?? 600)) : f
            new = group.edges(width: snap(width, group), cwPitch: cwPitch)
        }
        guard new != shown else { return }
        shown = new
        setNeedsDisplay()
        onChange?(new)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard drag != nil else { return super.touchesEnded(touches, with: event) }
        endDrag()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard drag != nil else { return super.touchesCancelled(touches, with: event) }
        endDrag()
    }

    private func endDrag() {
        drag = nil
        refit()
        setNeedsDisplay()
    }

    private func snap(_ v: Int, _ group: FilterGroup) -> Int {
        let step = group.step
        return Int((Double(v) / Double(step)).rounded()) * step
    }
}
