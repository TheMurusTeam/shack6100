import AppKit
import X6100Kit

/// Classic filter display: the passband as a trapezoid ("cage") on a kHz
/// scale, with a vertical line at zero (the dial frequency). Drawn like
/// the band on the spectrum: USB/USB-D/CW above zero, LSB/LSB-D/CW-R
/// mirrored below it, AM/NFM on both sides. In CW the red line is at the
/// pitch: a signal on the dial is heard at the pitch, so that is where the
/// dial is on this audio scale (and the spectrum is shifted to match).
///
/// Behind the cage, the radio's RF spectrum around the dial (the scope
/// frames, `showSpectrum`): blue inside the passband, grey outside, so
/// the signals just outside the filter show while moving its edges. Its
/// vertical scale follows the part on show (floor and peaks).
///
/// The manual notch (`notch`) cuts the cage's profile down to the base as
/// an arrow: a fixed 300 Hz opening at the top, centre − width to centre +
/// width at the base. Shown only when it is on, not AUTO and
/// not in AM/NFM, like on the radio. When `isNotchEditable` it can be
/// dragged; its new centre goes to `onNotchChange`.
///
/// When `isEditable`, the edges can be dragged (and in SSB/data the whole
/// passband, by dragging inside it), and the scroll wheel moves the edge
/// nearest to the pointer. Every change goes to `onChange`.
final class FilterShapeView: NSView {
    var onChange: ((FilterEdges) -> Void)?
    var onNotchChange: ((Int) -> Void)?

    /// The radio's notch. Ignored while the user is dragging it.
    var notch: NotchState? {
        get { shownNotch }
        set {
            guard drag?.handle != .notch, newValue != shownNotch else { return }
            shownNotch = newValue
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    var isNotchEditable = false {
        didSet { if isNotchEditable != oldValue { window?.invalidateCursorRects(for: self) } }
    }

    var mode: OperatingMode? { didSet { if mode != oldValue { refit(); scaleReset = true; needsDisplay = true } } }
    var cwPitch: Int? { didSet { if cwPitch != oldValue { needsDisplay = true } } }
    var isEditable = false {
        didSet { if isEditable != oldValue { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    }
    /// Dial frequency (Hz), to place the RF spectrum.
    var dial: Int? { didSet { if dial != oldValue { needsDisplay = true } } }

    /// The radio's filter. Ignored while the user is dragging.
    var edges: FilterEdges? {
        get { shown }
        set {
            guard drag == nil, newValue != shown else { return }
            shown = newValue
            refit()
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    // Style (Attributes inspector).
    @IBInspectable var plotBackgroundColor: NSColor? { didSet { needsDisplay = true } }
    /// Unused since the notch is drawn as an arrow in the cage's outline
    /// (kept so XIBs that set it still load cleanly).
    @IBInspectable var notchColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.5) { didSet { needsDisplay = true } }
    @IBInspectable var spectrumInsideColor: NSColor = .systemCyan { didSet { needsDisplay = true } }
    @IBInspectable var spectrumOutsideColor: NSColor = .systemGray { didSet { needsDisplay = true } }
    @IBInspectable var spectrumFillOpacity: CGFloat = 0.35 { didSet { needsDisplay = true } }
    @IBInspectable var cageFillColor: NSColor = NSColor.systemTeal.withAlphaComponent(0.15) { didSet { needsDisplay = true } }
    @IBInspectable var cageStrokeColor: NSColor = .systemTeal { didSet { needsDisplay = true } }
    @IBInspectable var zeroLineColor: NSColor = NSColor.systemRed.withAlphaComponent(0.9) { didSet { needsDisplay = true } }
    @IBInspectable var pitchColor: NSColor = NSColor.systemYellow.withAlphaComponent(0.8) { didSet { needsDisplay = true } }
    @IBInspectable var scaleColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.35) { didSet { needsDisplay = true } }
    @IBInspectable var labelColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.85) { didSet { needsDisplay = true } }
    @IBInspectable var disabledColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.35) { didSet { needsDisplay = true } }
    @IBInspectable var labelFontSize: CGFloat = 10 { didSet { needsDisplay = true } }
    @IBInspectable var scaleFontSize: CGFloat = 8 { didSet { needsDisplay = true } }

    private var shown: FilterEdges?
    private var shownNotch: NotchState?

    // RF spectrum: smoothed scope bins and the vertical scale.
    private var scopeValues: [Float] = []
    private var scopeLower = 0
    private var scopeUpper = 0
    private var scaleFloor: Float = 0
    private var scaleTop: Float = 0
    private var scaleReset = true
    private static let smoothing: Float = 0.5      // weight of the newest frame
    private static let scaleFollow: Float = 0.05   // slow side of the scale
    private static let minimumRange: Float = 30    // scope units (0…200)
    /// Top of the scale in Hz; changes only when not dragging, so the
    /// scale stays still under the mouse.
    private var axisTop = 3000

    private enum Handle { case low, high, shift, width, notch }
    private struct Drag {
        var handle: Handle
        var startAudio: Int
        var startEdges: FilterEdges
    }
    private var drag: Drag?
    private var stepper = ScrollStepper()
    private static let grab: CGFloat = 6

    private var group: FilterGroup? { mode.map(FilterGroup.init) }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    // MARK: Geometry

    private var captionHeight: CGFloat { labelFontSize + 4 }
    private var scaleHeight: CGFloat { scaleFontSize + 4 }

    private var plot: NSRect {
        NSRect(x: bounds.minX + 4, y: bounds.minY + scaleHeight,
               width: max(bounds.width - 8, 1), height: max(bounds.height - scaleHeight - captionHeight, 1))
    }

    /// Signed axis: the edges' positions with the dial at 0.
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

    /// Audio frequency under the pointer (distance from zero on the
    /// filter's side).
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
        let r = e.radioRange(dial: 0, mode: mode, pitch: 0)   // audio, not RF: no pitch offset
        return x(r.lowerBound)...x(r.upperBound)
    }

    /// Horizontal extent of the notch as the radio draws it, when shown.
    private var notchSpan: ClosedRange<CGFloat>? {
        guard let n = shownNotch, n.isShown(in: mode) else { return nil }
        let mirrored = mode == .lsb || mode == .lsbData || mode == .cwr
        let a = n.audioRange
        let xs = mirrored ? [x(-a.upperBound), x(-a.lowerBound)] : [x(a.lowerBound), x(a.upperBound)]
        // At least 3 points wide, so it can be seen and grabbed.
        let mid = (xs[0] + xs[1]) / 2, half = max((xs[1] - xs[0]) / 2, 1.5)
        return (mid - half)...(mid + half)
    }

    /// The notch's opening at the top of the cage, Hz: fixed, so the notch
    /// reads as an arrow pointing down to its real width at the base.
    /// Wider than the widest notch (100 Hz each side, 200 at the base).
    static let notchTopHz = 300

    /// The notch's opening at the top (at least as wide as at the base);
    /// also where it is grabbed.
    private var notchTop: ClosedRange<CGFloat>? {
        guard let n = notchSpan else { return nil }
        let half = max(abs(x(Self.notchTopHz / 2) - x(0)), (n.upperBound - n.lowerBound) / 2)
        let mid = (n.lowerBound + n.upperBound) / 2
        return (mid - half)...(mid + half)
    }

    /// Picks a scale that leaves some room above the filter.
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
        needsDisplay = true
    }

    func clearSpectrum() {
        scopeValues = []
        scaleReset = true
        needsDisplay = true
    }

    /// Scope value at an RF frequency (linear between bin centres), nil
    /// outside the scope span.
    private func scopeValue(at f: Double) -> Float? {
        let n = scopeValues.count
        guard n > 1, scopeUpper > scopeLower else { return nil }
        let pos = (f - Double(scopeLower)) / Double(scopeUpper - scopeLower) * Double(n) - 0.5
        guard pos >= 0, pos <= Double(n - 1) else { return nil }
        let i = Int(pos), t = Float(pos - Double(i))
        let a = scopeValues[i], b = scopeValues[min(i + 1, n - 1)]
        return a + (b - a) * t
    }

    /// Where the dial is on the audio scale: 0, in CW the pitch (CW-R: −pitch).
    private var dialAudioOffset: Int {
        guard group == .cw, let pitch = cwPitch else { return 0 }
        return mode == .cwr ? -pitch : pitch
    }

    /// Fits the scale to the part on show: the floor follows the lowest
    /// value (down at once, up slowly), the top the highest (up at once,
    /// down slowly).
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

    /// The spectrum line across the plot, or nil.
    private func spectrumPath(in p: NSRect) -> NSBezierPath? {
        guard let dial, !scopeValues.isEmpty else { return nil }
        let a = axis
        let range = CGFloat(scaleTop - scaleFloor)
        guard range > 0 else { return nil }
        let path = NSBezierPath()
        var started = false
        let columns = Int(p.width.rounded(.up))
        for c in 0...columns {
            let px = p.minX + CGFloat(c)
            let s = Double(a.lowerBound) + Double(a.upperBound - a.lowerBound) * Double((px - p.minX) / p.width)
            guard let v = scopeValue(at: Double(dial) + s - Double(dialAudioOffset)) else { continue }
            let level = min(max(CGFloat(v - scaleFloor) / range, 0), 1)
            let pt = NSPoint(x: px, y: p.minY + level * (p.height - 3))
            if started { path.line(to: pt) } else { path.move(to: pt); started = true }
        }
        return started ? path : nil
    }

    private func drawSpectrum(in p: NSRect, cage: NSBezierPath?) {
        guard let line = spectrumPath(in: p) else { return }
        let fill = line.copy() as! NSBezierPath
        fill.line(to: NSPoint(x: line.currentPoint.x, y: p.minY))
        fill.line(to: NSPoint(x: line.bounds.minX, y: p.minY))
        fill.close()
        line.lineWidth = 1

        func paint(_ color: NSColor) {
            color.withAlphaComponent(spectrumFillOpacity).setFill()
            fill.fill()
            color.setStroke()
            line.stroke()
        }

        // Outside the cage: grey (everything but the cage).
        NSGraphicsContext.saveGraphicsState()
        let outside = NSBezierPath(rect: bounds)
        if let cage { outside.append(cage) }
        outside.windingRule = .evenOdd
        outside.addClip()
        paint(spectrumOutsideColor)
        NSGraphicsContext.restoreGraphicsState()

        // Inside: blue.
        if let cage {
            NSGraphicsContext.saveGraphicsState()
            cage.addClip()
            paint(spectrumInsideColor)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        if let plotBackgroundColor {
            plotBackgroundColor.setFill()
            bounds.fill()
        }
        let p = plot
        guard let mode, let group else { return }
        let enabled = isEditable

        // Scale: ticks every kHz (500 Hz on short scales), labels in kHz.
        let tick = axisTop <= 2000 ? 500 : 1000
        let scaleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: scaleFontSize, weight: .regular),
            .foregroundColor: scaleColor,
        ]
        scaleColor.setStroke()
        let baseline = NSBezierPath()
        baseline.move(to: NSPoint(x: p.minX, y: p.minY + 0.5))
        baseline.line(to: NSPoint(x: p.maxX, y: p.minY + 0.5))
        baseline.lineWidth = 1
        baseline.stroke()
        var s = (axis.lowerBound / tick) * tick
        while s <= axis.upperBound {
            let tx = x(s).rounded() + 0.5
            let mark = NSBezierPath()
            mark.move(to: NSPoint(x: tx, y: p.minY))
            mark.line(to: NSPoint(x: tx, y: p.minY - 3))
            mark.lineWidth = 1
            mark.stroke()
            if s != 0 {
                let label = (tick == 500 && abs(s) % 1000 != 0 ? String(format: "%.1f", Double(abs(s)) / 1000) : "\(abs(s) / 1000)") as NSString
                let size = label.size(withAttributes: scaleAttributes)
                let lx = min(max(tx - size.width / 2, bounds.minX), bounds.maxX - size.width)
                label.draw(at: NSPoint(x: lx, y: bounds.minY), withAttributes: scaleAttributes)
            }
            s += tick
        }

        // Cage, with the RF spectrum between its fill and its outline.
        var shape: NSBezierPath?
        if let e = shown, let c = cage(e) {
            let top = p.maxY - 1
            let skirt = min(6, (c.upperBound - c.lowerBound) / 4)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: c.lowerBound, y: p.minY))
            path.line(to: NSPoint(x: c.lowerBound + skirt, y: top))
            // The notch cuts the profile down to the base, as an arrow: a
            // fixed opening at the top, its width at the base (only where
            // it falls on the flat top of the cage).
            if let n = notchSpan, let t = notchTop {
                let lo = c.lowerBound + skirt, hi = c.upperBound - skirt
                let a = max(t.lowerBound, lo), b = min(t.upperBound, hi)
                let a0 = min(max(n.lowerBound, lo), hi), b0 = max(min(n.upperBound, hi), lo)
                if a < b {
                    path.line(to: NSPoint(x: a, y: top))
                    path.line(to: NSPoint(x: a0, y: p.minY))
                    path.line(to: NSPoint(x: b0, y: p.minY))
                    path.line(to: NSPoint(x: b, y: top))
                }
            }
            path.line(to: NSPoint(x: c.upperBound - skirt, y: top))
            path.line(to: NSPoint(x: c.upperBound, y: p.minY))
            path.close()
            (enabled ? cageFillColor : cageFillColor.withAlphaComponent(cageFillColor.alphaComponent * 0.5)).setFill()
            path.fill()
            shape = path
        }
        drawSpectrum(in: p, cage: shape)
        if let shape {
            (enabled ? cageStrokeColor : disabledColor).setStroke()
            shape.lineWidth = 1.5
            shape.stroke()
        }

        // The dial: zero, in CW the pitch.
        let zx = x(dialAudioOffset).rounded() + 0.5
        let zero = NSBezierPath()
        zero.move(to: NSPoint(x: zx, y: p.minY))
        zero.line(to: NSPoint(x: zx, y: bounds.maxY - captionHeight + 2))
        zero.lineWidth = 1
        zeroLineColor.setStroke()
        zero.stroke()

        // Caption: the edges, or the width.
        if let e = shown {
            let approx = e.isExact ? "" : "≈ "
            let text = (group.hasTwoEdges ? "\(approx)\(e.low) – \(e.high)" : "\(approx)BW \(e.width)") as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: labelFontSize, weight: .medium),
                .foregroundColor: enabled ? labelColor : disabledColor,
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - captionHeight + 1), withAttributes: attributes)
        }
    }

    // MARK: Cursor

    override func resetCursorRects() {
        if isNotchEditable, let n = notchTop {
            addCursorRect(NSRect(x: n.lowerBound - 3, y: plot.minY, width: n.upperBound - n.lowerBound + 6, height: plot.height),
                          cursor: .resizeLeftRight)
        }
        guard isEditable, let group, let e = shown, let c = cage(e) else { return }
        let h = plot.height
        for edgeX in [c.lowerBound, c.upperBound] {
            addCursorRect(NSRect(x: edgeX - Self.grab, y: plot.minY, width: 2 * Self.grab, height: h), cursor: .resizeLeftRight)
        }
        if group.hasTwoEdges, c.upperBound - c.lowerBound > 4 * Self.grab {
            addCursorRect(NSRect(x: c.lowerBound + Self.grab, y: plot.minY,
                                 width: c.upperBound - c.lowerBound - 2 * Self.grab, height: h), cursor: .openHand)
        }
    }

    // MARK: Mouse

    /// Which part of the filter is at `px`.
    private func handle(atX px: CGFloat) -> Handle? {
        guard let group, let mode, let e = shown, let c = cage(e) else { return nil }
        let nearLeft = abs(px - c.lowerBound) <= Self.grab
        let nearRight = abs(px - c.upperBound) <= Self.grab
        guard group.hasTwoEdges else { return nearLeft || nearRight ? .width : nil }
        // On the lower sideband the low edge is the right one.
        let mirrored = mode == .lsb || mode == .lsbData
        if nearLeft { return mirrored ? .high : .low }
        if nearRight { return mirrored ? .low : .high }
        if px > c.lowerBound, px < c.upperBound { return .shift }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let px = convert(event.locationInWindow, from: nil).x
        // The notch first: it sits inside the cage, over the "move" area.
        if isNotchEditable, let n = notchTop, px >= n.lowerBound - 3, px <= n.upperBound + 3 {
            drag = Drag(handle: .notch, startAudio: audio(atX: px), startEdges: shown ?? FilterEdges(low: 0, high: 1))
            return
        }
        guard isEditable, let e = shown else { return }
        guard let h = handle(atX: px) else { return }
        drag = Drag(handle: h, startAudio: audio(atX: px), startEdges: e)
        if h == .shift { NSCursor.closedHand.push() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = drag else { return }
        let px = convert(event.locationInWindow, from: nil).x
        if d.handle == .notch {
            guard var n = shownNotch else { return }
            let center = NotchState.snapCenter(audio(atX: px))
            guard center != n.center else { return }
            n.center = center
            shownNotch = n
            needsDisplay = true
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
        needsDisplay = true
        onChange?(new)
    }

    override func mouseUp(with event: NSEvent) {
        guard let d = drag else { return }
        if d.handle == .shift { NSCursor.pop() }
        drag = nil
        refit()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        guard isEditable, drag == nil, let group, let e = shown, let c = cage(e) else {
            super.scrollWheel(with: event)
            return
        }
        let n = stepper.steps(for: event)
        guard n != 0 else { return }
        let delta = n * group.step
        let new: FilterEdges
        if group.hasTwoEdges {
            let px = convert(event.locationInWindow, from: nil).x
            let leftIsLow = !(mode == .lsb || mode == .lsbData)
            let nearLeft = abs(px - c.lowerBound) < abs(px - c.upperBound)
            if nearLeft == leftIsLow {
                new = group.clamp(low: e.low + delta, high: e.high)
            } else {
                new = group.clamp(low: e.low, high: e.high + delta, keepingLow: true)
            }
        } else {
            new = group.edges(width: e.width + delta, cwPitch: cwPitch)
        }
        guard new != e else { return }
        shown = new
        refit()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        onChange?(new)
    }

    private func snap(_ v: Int, _ group: FilterGroup) -> Int {
        let step = group.step
        return Int((Double(v) / Double(step)).rounded()) * step
    }
}
