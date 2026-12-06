import UIKit
import ShackCore
import X6100Kit

/// Tuning display of RTTY, as the Mac's RTTYTuningView: the audio around
/// the two tones, zoomed (a spectrum on top, a waterfall below), with the
/// mark and space markers where the decoder listens. Tap a signal to bring
/// it onto the markers (`onTune` gets its audio Hz); drag sideways to move
/// by `nudgeStep` Hz every few points (`onNudge`).
final class RTTYTuningView: YUpView {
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

    @IBInspectable var spectrumFraction: CGFloat = 0.4 { didSet { setNeedsDisplay() } }
    @IBInspectable var plotBackgroundColor: UIColor = .black { didSet { setNeedsDisplay() } }
    @IBInspectable var traceColor: UIColor = .systemCyan { didSet { setNeedsDisplay() } }
    @IBInspectable var markColor: UIColor = .systemYellow { didSet { setNeedsDisplay() } }
    @IBInspectable var spaceColor: UIColor = .systemOrange { didSet { setNeedsDisplay() } }
    @IBInspectable var scaleColor: UIColor = UIColor(white: 1, alpha: 0.35) { didSet { setNeedsDisplay() } }
    @IBInspectable var nudgeStep: Double = 10
    /// Points of drag per nudge step.
    @IBInspectable var pointsPerStep: CGFloat = 12

    /// dB from the noise in the filter to full colour.
    static let rangeDB: Float = 30
    private var trace: [Float] = []
    private var floorDB: Float = -100
    private var topDB: Float = -40
    private var pixels: [UInt32] = []
    private var columns = 0
    private var rows = 0
    private var dragRemainder: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        backgroundColor = .black
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    /// The span shown and where the tones are.
    func setTones(mark: Double, space: Double, low: Double, high: Double) {
        let changed = low != self.low || high != self.high
        self.mark = mark
        self.space = space
        self.low = low
        self.high = high
        if changed { clearHistory() }
        setNeedsDisplay()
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
        setNeedsDisplay()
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
        setNeedsDisplay()
    }

    func clear() {
        trace = []
        clearHistory()
        markDB = -120
        spaceDB = -120
        setNeedsDisplay()
    }

    private func clearHistory() {
        pixels = []
        columns = 0
        rows = 0
    }

    // MARK: Geometry (y up)

    private var spectrumRect: CGRect {
        let h = (bounds.height * spectrumFraction).rounded()
        return CGRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
    }

    private var waterfallRect: CGRect {
        CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - spectrumRect.height)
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

    override func drawYUp(_ ctx: CGContext) {
        plotBackgroundColor.setFill()
        ctx.fill(bounds)

        if let image = waterfallImage() {
            ctx.interpolationQuality = .none
            ctx.draw(image, in: waterfallRect)
        }

        // Spectrum.
        let s = spectrumRect
        if trace.count > 1 {
            let range = CGFloat(max(topDB - floorDB, 1))
            let path = UIBezierPath()
            for (i, v) in trace.enumerated() {
                let px = s.minX + s.width * CGFloat(i) / CGFloat(trace.count - 1)
                let level = min(max(CGFloat(v - floorDB) / range, 0), 1)
                let p = CGPoint(x: px, y: s.minY + 1 + level * (s.height - 3))
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            traceColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        scaleColor.setStroke()
        let sep = UIBezierPath()
        sep.move(to: CGPoint(x: s.minX, y: s.minY + 0.5))
        sep.addLine(to: CGPoint(x: s.maxX, y: s.minY + 0.5))
        sep.stroke()

        // Scale: ticks every 100 Hz, labels every 200 Hz.
        var f = (low / 100).rounded(.up) * 100
        while f <= high {
            let tx = x(f).rounded() + 0.5
            let tick = UIBezierPath()
            tick.move(to: CGPoint(x: tx, y: s.minY))
            tick.addLine(to: CGPoint(x: tx, y: s.minY + (Int(f) % 200 == 0 ? 5 : 3)))
            scaleColor.setStroke()
            tick.stroke()
            if Int(f) % 200 == 0 {
                text("\(Int(f))", at: CGPoint(x: tx, y: s.minY + 5),
                     font: .monospacedDigitSystemFont(ofSize: 10, weight: .regular), color: scaleColor, centered: true)
            }
            f += 100
        }

        // Markers, over the whole height, like the radio's.
        for (hz, color, name) in [(mark, markColor, "M"), (space, spaceColor, "S")] {
            let mx = x(hz).rounded() + 0.5
            let line = UIBezierPath()
            line.move(to: CGPoint(x: mx, y: 0))
            line.addLine(to: CGPoint(x: mx, y: bounds.maxY))
            line.setLineDash([4, 3], count: 2, phase: 0)
            line.lineWidth = 1
            color.setStroke()
            line.stroke()
            text(name, at: CGPoint(x: mx + 3, y: bounds.maxY - 14), size: 11, weight: .bold, color: color)
        }

        drawLevelBars()
    }

    /// Mark and space energies as two small bars in the bottom-left corner,
    /// dimmed while the squelch is closed.
    private func drawLevelBars() {
        let base = max(markDB, spaceDB) - 30
        let box = CGRect(x: 6, y: 6, width: 48, height: 24)
        UIColor(white: 0, alpha: 0.6).setFill()
        UIBezierPath(roundedRect: box.insetBy(dx: -3, dy: -3), cornerRadius: 3).fill()
        for (i, (db, color)) in [(markDB, markColor), (spaceDB, spaceColor)].enumerated() {
            let level = CGFloat(min(max((db - base) / 30, 0), 1))
            let r = CGRect(x: box.minX, y: box.minY + CGFloat(i == 0 ? 13 : 0), width: box.width * level, height: 10)
            color.withAlphaComponent(squelchOpen ? 1 : 0.4).setFill()
            UIBezierPath(rect: r).fill()
        }
    }

    // MARK: Touch

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        onTune?(hz(g.location(in: self).x))
    }

    /// Right moves the signal up, left down, one step every few points.
    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            dragRemainder = 0
        case .changed:
            dragRemainder += g.translation(in: self).x
            g.setTranslation(.zero, in: self)
            let steps = Int(dragRemainder / pointsPerStep)
            if steps != 0 {
                dragRemainder -= CGFloat(steps) * pointsPerStep
                onNudge?(Double(steps) * nudgeStep)
            }
        default:
            break
        }
    }
}
