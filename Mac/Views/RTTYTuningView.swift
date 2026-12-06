import AppKit
import ShackCore
import X6100Kit

/// Tuning display of RTTY: the audio around the two tones, zoomed (a
/// spectrum on top, a waterfall below), with the mark and space markers
/// where the decoder listens. Click a signal to bring it onto the markers
/// (`onTune` gets its audio Hz); the scroll wheel moves by `nudgeStep` Hz
/// (`onNudge`).
final class RTTYTuningView: NSView {
    var onTune: ((Double) -> Void)?
    var onNudge: ((Double) -> Void)?

    /// Audio Hz at the left and right edges.
    private(set) var low: Double = 400
    private(set) var high: Double = 1200
    /// Mark and space tones (audio Hz).
    private var mark: Double = 885
    private var space: Double = 715
    /// Mark/space energies from the decoder, for the two bars.
    private var markDB: Float = -120
    private var spaceDB: Float = -120
    private var squelchOpen = false
    /// The radio's filter (audio Hz): the noise inside it sets the scale.
    private var filterLow: Double = 500
    private var filterHigh: Double = 1100

    @IBInspectable var spectrumFraction: CGFloat = 0.4 { didSet { needsDisplay = true } }
    @IBInspectable var plotBackgroundColor: NSColor = .black { didSet { needsDisplay = true } }
    @IBInspectable var traceColor: NSColor = .systemCyan { didSet { needsDisplay = true } }
    @IBInspectable var markColor: NSColor = .systemYellow { didSet { needsDisplay = true } }
    @IBInspectable var spaceColor: NSColor = .systemOrange { didSet { needsDisplay = true } }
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

    /// The span shown and where the tones are.
    func setTones(mark: Double, space: Double, low: Double, high: Double) {
        let changed = low != self.low || high != self.high
        self.mark = mark
        self.space = space
        self.low = low
        self.high = high
        if changed { clearHistory() }
        needsDisplay = true
    }

    /// The radio's filter (audio Hz).
    func setFilter(low: Double, high: Double) {
        filterLow = low
        filterHigh = high
    }

    func setLevels(_ t: RTTYDecoder.Tuning) {
        markDB = t.markDB
        spaceDB = t.spaceDB
        squelchOpen = t.squelchOpen
        needsDisplay = true
    }

    /// A new spectrum (dB per column, any count: resampled to the width).
    func add(spectrum values: [Float]) {
        guard !values.isEmpty else { return }
        trace = values
        // Scale on the noise inside the filter, as CW's: outside it the
        // span is far below, and a floor taken from the whole span (or a top
        // following the peaks) made the filter's own noise look like a
        // strong signal. The floor is the median inside the filter, the top
        // a fixed range above it: a signal stands out, noise stays dark.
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
        markDB = -120
        spaceDB = -120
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
            // Resized (the window): the rows so far, stretched to the new
            // width, the newest kept on top.
            let black = WaterfallPalette.pack(r: 0, g: 0, b: 0)
            var resized = [UInt32](repeating: black, count: w * h)
            if columns > 0, rows > 0, pixels.count == columns * rows {
                for r in 0..<min(rows, h) {
                    for c in 0..<w { resized[r * w + c] = pixels[r * columns + c * columns / w] }
                }
            }
            columns = w
            rows = h
            pixels = resized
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

        // Markers, over the whole height, like the radio's.
        for (hz, color, name) in [(mark, markColor, "M"), (space, spaceColor, "S")] {
            let mx = x(hz).rounded() + 0.5
            let line = NSBezierPath()
            line.move(to: NSPoint(x: mx, y: 0))
            line.line(to: NSPoint(x: mx, y: bounds.maxY))
            line.setLineDash([4, 3], count: 2, phase: 0)
            line.lineWidth = 1
            color.setStroke()
            line.stroke()
            (name as NSString).draw(at: NSPoint(x: mx + 3, y: bounds.maxY - 12),
                                    withAttributes: [.font: NSFont.boldSystemFont(ofSize: 9), .foregroundColor: color])
        }

        drawLevelBars()
    }

    /// Mark and space energies as two small bars in the bottom-left corner,
    /// dimmed while the squelch is closed.
    private func drawLevelBars() {
        let base = max(markDB, spaceDB) - 30
        let box = NSRect(x: 6, y: 6, width: 40, height: 22)
        NSColor(calibratedWhite: 0, alpha: 0.6).setFill()
        NSBezierPath(roundedRect: box.insetBy(dx: -3, dy: -3), xRadius: 3, yRadius: 3).fill()
        for (i, (db, color)) in [(markDB, markColor), (spaceDB, spaceColor)].enumerated() {
            let level = CGFloat(min(max((db - base) / 30, 0), 1))
            let r = NSRect(x: box.minX, y: box.minY + CGFloat(i == 0 ? 12 : 0), width: box.width * level, height: 9)
            color.withAlphaComponent(squelchOpen ? 1 : 0.4).setFill()
            r.fill()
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
