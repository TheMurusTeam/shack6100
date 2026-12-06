import AppKit
import ShackCore
import X6100Kit

/// Tuning display of CW: the audio around the pitch, zoomed (a spectrum on
/// top, a waterfall below), with the pitch marker (where a signal is heard
/// at the radio's frequency, in the middle of the filter), the tone the
/// decoder follows, and at the top a centring bar like the radio's: blocks
/// of 10 Hz either side of the pitch, green within ±10 Hz. Click a signal to
/// bring it onto the pitch (`onTune` gets its audio Hz); the scroll wheel
/// moves by `nudgeStep` Hz (`onNudge`).
final class CWTuningView: NSView {
    var onTune: ((Double) -> Void)?
    var onNudge: ((Double) -> Void)?

    /// Audio Hz at the left and right edges.
    private(set) var low: Double = 400
    private(set) var high: Double = 1200
    /// The CW pitch (audio Hz) and the filter's edges.
    private var pitch: Double = 600
    private var filterLow: Double = 350
    private var filterHigh: Double = 850
    /// The tone the decoder follows; nil: no signal.
    private var tone: Double?

    @IBInspectable var spectrumFraction: CGFloat = 0.4 { didSet { needsDisplay = true } }
    @IBInspectable var plotBackgroundColor: NSColor = .black { didSet { needsDisplay = true } }
    @IBInspectable var traceColor: NSColor = .systemCyan { didSet { needsDisplay = true } }
    @IBInspectable var pitchColor: NSColor = .systemYellow { didSet { needsDisplay = true } }
    @IBInspectable var toneColor: NSColor = .systemGreen { didSet { needsDisplay = true } }
    @IBInspectable var filterColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.08) { didSet { needsDisplay = true } }
    @IBInspectable var scaleColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.35) { didSet { needsDisplay = true } }
    @IBInspectable var nudgeStep: Double = 10

    /// dB from the noise in the filter to full colour.
    static let rangeDB: Float = 30
    private var trace: [Float] = []
    private var floorDB: Float = -100
    private var topDB: Float = -40
    private var pixels: [UInt32] = []
    private var columns = 0
    private var rows = 0
    private var stepper = ScrollStepper()

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    /// The pitch, the filter and the span shown (audio Hz).
    func setPitch(_ pitch: Double, filterLow: Double, filterHigh: Double, low: Double, high: Double) {
        let changed = low != self.low || high != self.high
        self.pitch = pitch
        self.filterLow = filterLow
        self.filterHigh = filterHigh
        self.low = low
        self.high = high
        if changed { clearHistory() }
        needsDisplay = true
    }

    /// The decoder's tone while it hears a signal, else nil.
    func setTone(_ hz: Double?) {
        guard hz != tone else { return }
        tone = hz
        needsDisplay = true
    }

    /// A new spectrum (dB per column, any count: resampled to the width).
    func add(spectrum values: [Float]) {
        guard !values.isEmpty else { return }
        trace = values
        // Scale on the noise inside the filter: the narrow CW filter leaves
        // the rest of the span far below, and a floor taken from the whole
        // span made the filter's own noise look like a strong signal. The
        // floor is the median inside the filter, the top a fixed range above
        // it (a signal stands out, noise stays dark).
        let n = values.count
        let span = max(high - low, 1)
        let a = min(max(Int((filterLow - low) / span * Double(n)), 0), n - 1)
        let b = min(max(Int((filterHigh - low) / span * Double(n)), a), n - 1)
        let inside = values[a...b].sorted()
        let noise = inside[inside.count / 2]
        floorDB += (noise + 3 - floorDB) * 0.1          // noise a little above black
        topDB = floorDB + Self.rangeDB
        addRow(values)
        needsDisplay = true
    }

    func clear() {
        trace = []
        clearHistory()
        tone = nil
        needsDisplay = true
    }

    private func clearHistory() {
        pixels = []
        columns = 0
        rows = 0
    }

    // MARK: Geometry

    private var spectrumRect: NSRect {
        let h = (bounds.height * spectrumFraction).rounded()
        return NSRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
    }

    private var waterfallRect: NSRect {
        NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - spectrumRect.height)
    }

    private func x(_ hz: Double) -> CGFloat {
        CGFloat((hz - low) / (high - low)) * bounds.width
    }

    private func hz(_ x: CGFloat) -> Double {
        low + Double(x / max(bounds.width, 1)) * (high - low)
    }

    // MARK: Waterfall

    private func addRow(_ values: [Float]) {
        let w = max(1, Int(waterfallRect.width)), h = max(1, Int(waterfallRect.height))
        if w != columns || h != rows {
            columns = w
            rows = h
            pixels = [UInt32](repeating: WaterfallPalette.pack(r: 0, g: 0, b: 0), count: w * h)
        }
        // Scroll down one row, newest on top (row 0 of the image).
        pixels.withUnsafeMutableBufferPointer { p in
            guard let base = p.baseAddress else { return }
            memmove(base + w, base, (h - 1) * w * MemoryLayout<UInt32>.size)
        }
        let range = max(topDB - floorDB, 1)
        for c in 0..<w {
            let v = values[min(values.count - 1, c * values.count / w)]
            let level = min(max((v - floorDB) / range, 0), 1)
            pixels[c] = WaterfallPalette.color(UInt8(level * Float(ScopeFrame.maxValue)))
        }
    }

    private func waterfallImage() -> CGImage? {
        guard columns > 0, rows > 0 else { return nil }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: columns * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        plotBackgroundColor.setFill()
        bounds.fill()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if let image = waterfallImage() {
            ctx.interpolationQuality = .none
            ctx.draw(image, in: waterfallRect)
        }

        // The filter, under the trace.
        let fl = x(filterLow), fh = x(filterHigh)
        filterColor.setFill()
        NSRect(x: fl, y: 0, width: max(fh - fl, 1), height: bounds.height).fill(using: .sourceOver)

        // Spectrum.
        let s = spectrumRect
        if trace.count > 1 {
            let range = CGFloat(max(topDB - floorDB, 1))
            let path = NSBezierPath()
            for (i, v) in trace.enumerated() {
                let px = s.minX + s.width * CGFloat(i) / CGFloat(trace.count - 1)
                let level = min(max(CGFloat(v - floorDB) / range, 0), 1)
                let p = NSPoint(x: px, y: s.minY + 1 + level * (s.height - 3))
                if i == 0 { path.move(to: p) } else { path.line(to: p) }
            }
            traceColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        scaleColor.setStroke()
        let sep = NSBezierPath()
        sep.move(to: NSPoint(x: s.minX, y: s.minY + 0.5))
        sep.line(to: NSPoint(x: s.maxX, y: s.minY + 0.5))
        sep.stroke()

        // Scale: ticks every 100 Hz, labels every 200 Hz.
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular),
            .foregroundColor: scaleColor,
        ]
        var f = (low / 100).rounded(.up) * 100
        while f <= high {
            let tx = x(f).rounded() + 0.5
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: tx, y: s.minY))
            tick.line(to: NSPoint(x: tx, y: s.minY + (Int(f) % 200 == 0 ? 5 : 3)))
            tick.stroke()
            if Int(f) % 200 == 0 {
                let label = "\(Int(f))" as NSString
                let size = label.size(withAttributes: attributes)
                label.draw(at: NSPoint(x: tx - size.width / 2, y: s.minY + 5), withAttributes: attributes)
            }
            f += 100
        }

        // Pitch, over the whole height; the decoder's tone.
        let px = x(pitch).rounded() + 0.5
        let line = NSBezierPath()
        line.move(to: NSPoint(x: px, y: 0))
        line.line(to: NSPoint(x: px, y: bounds.maxY))
        line.setLineDash([4, 3], count: 2, phase: 0)
        line.lineWidth = 1
        pitchColor.setStroke()
        line.stroke()
        if let t = tone {
            let tx = x(t).rounded() + 0.5
            let tl = NSBezierPath()
            tl.move(to: NSPoint(x: tx, y: s.minY))
            tl.line(to: NSPoint(x: tx, y: s.maxY))
            tl.lineWidth = 2
            toneColor.withAlphaComponent(0.8).setStroke()
            tl.stroke()
        }
        drawCentring()
    }

    /// The radio's centring bar (cw_tune_ui): 15 blocks of 10 Hz around the
    /// pitch, the one of the tone lit; green within ±10 Hz, yellow ±30,
    /// red beyond.
    private func drawCentring() {
        let n = 15, bw: CGFloat = 5, gap: CGFloat = 3
        let w = CGFloat(n) * (bw + gap) + gap, h: CGFloat = 12
        let box = NSRect(x: (bounds.midX - w / 2).rounded(), y: bounds.maxY - h - 4, width: w, height: h)
        NSColor(calibratedWhite: 0, alpha: 0.6).setFill()
        NSBezierPath(roundedRect: box.insetBy(dx: -3, dy: -2), xRadius: 3, yRadius: 3).fill()
        var lit: Int?
        var color = NSColor.systemGreen
        if let t = tone {
            let d = t - pitch
            lit = min(max(Int((d / 10).rounded()) + n / 2, 0), n - 1)
            color = abs(d) <= 10 ? .systemGreen : abs(d) <= 30 ? .systemYellow : .systemRed
        }
        for i in 0..<n {
            let r = NSRect(x: box.minX + gap + CGFloat(i) * (bw + gap), y: box.minY + 1, width: bw, height: h - 2)
            if i == lit {
                color.setFill()
            } else {
                NSColor(calibratedWhite: i == n / 2 ? 0.55 : 0.3, alpha: 1).setFill()
            }
            NSBezierPath(roundedRect: r, xRadius: 1, yRadius: 1).fill()
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        onTune?(hz(p.x))
    }

    override func scrollWheel(with event: NSEvent) {
        let n = stepper.steps(for: event)
        guard n != 0 else { return }
        onNudge?(Double(n) * nudgeStep)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }
}
