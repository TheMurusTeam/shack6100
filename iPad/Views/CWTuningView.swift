import UIKit
import ShackCore
import X6100Kit

/// Tuning display of CW, as the Mac's CWTuningView: the audio around the
/// pitch, zoomed (a spectrum on top, a waterfall below), with the pitch
/// marker (where a signal is heard at the radio's frequency, in the middle
/// of the filter), the tone the decoder follows, and at the top a centring
/// bar like the radio's: blocks of 10 Hz either side of the pitch, green
/// within ±10 Hz. Tap a signal to bring it onto the pitch (`onTune` gets its
/// audio Hz); drag sideways to move by `nudgeStep` Hz every few points
/// (`onNudge`).
final class CWTuningView: YUpView {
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

    @IBInspectable var spectrumFraction: CGFloat = 0.4 { didSet { setNeedsDisplay() } }
    @IBInspectable var plotBackgroundColor: UIColor = .black { didSet { setNeedsDisplay() } }
    @IBInspectable var traceColor: UIColor = .systemCyan { didSet { setNeedsDisplay() } }
    @IBInspectable var pitchColor: UIColor = .systemYellow { didSet { setNeedsDisplay() } }
    @IBInspectable var toneColor: UIColor = .systemGreen { didSet { setNeedsDisplay() } }
    @IBInspectable var filterColor: UIColor = UIColor(white: 1, alpha: 0.08) { didSet { setNeedsDisplay() } }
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

    /// The pitch, the filter and the span shown (audio Hz).
    func setPitch(_ pitch: Double, filterLow: Double, filterHigh: Double, low: Double, high: Double) {
        let changed = low != self.low || high != self.high
        self.pitch = pitch
        self.filterLow = filterLow
        self.filterHigh = filterHigh
        self.low = low
        self.high = high
        if changed { clearHistory() }
        setNeedsDisplay()
    }

    /// The decoder's tone while it hears a signal, else nil.
    func setTone(_ hz: Double?) {
        guard hz != tone else { return }
        tone = hz
        setNeedsDisplay()
    }

    /// A new spectrum (dB per column, any count: resampled to the width).
    func add(spectrum values: [Float]) {
        guard !values.isEmpty else { return }
        trace = values
        // Scale on the noise inside the filter (as the Mac): the floor is
        // the median inside the filter, the top a fixed range above it.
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
        tone = nil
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
            // Resized: the rows so far, stretched to the new width.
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

    override func drawYUp(_ ctx: CGContext) {
        plotBackgroundColor.setFill()
        ctx.fill(bounds)

        if let image = waterfallImage() {
            ctx.interpolationQuality = .none
            ctx.draw(image, in: waterfallRect)
        }

        // The filter, under the trace.
        let fl = x(filterLow), fh = x(filterHigh)
        filterColor.setFill()
        UIBezierPath(rect: CGRect(x: fl, y: 0, width: max(fh - fl, 1), height: bounds.height)).fill()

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
        sep.lineWidth = 1
        sep.stroke()

        // Scale: ticks every 100 Hz, labels every 200 Hz.
        var f = (low / 100).rounded(.up) * 100
        while f <= high {
            let tx = x(f).rounded() + 0.5
            let tick = UIBezierPath()
            tick.move(to: CGPoint(x: tx, y: s.minY))
            tick.addLine(to: CGPoint(x: tx, y: s.minY + (Int(f) % 200 == 0 ? 5 : 3)))
            tick.lineWidth = 1
            tick.stroke()
            if Int(f) % 200 == 0 {
                text("\(Int(f))", at: CGPoint(x: tx, y: s.minY + 5),
                     font: .monospacedDigitSystemFont(ofSize: 9, weight: .regular), color: scaleColor, centered: true)
            }
            f += 100
        }

        // Pitch, over the whole height; the decoder's tone.
        let px = x(pitch).rounded() + 0.5
        let line = UIBezierPath()
        line.move(to: CGPoint(x: px, y: 0))
        line.addLine(to: CGPoint(x: px, y: bounds.maxY))
        line.setLineDash([4, 3], count: 2, phase: 0)
        line.lineWidth = 1
        pitchColor.setStroke()
        line.stroke()
        if let t = tone {
            let tx = x(t).rounded() + 0.5
            let tl = UIBezierPath()
            tl.move(to: CGPoint(x: tx, y: s.minY))
            tl.addLine(to: CGPoint(x: tx, y: s.maxY))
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
        let n = 15, bw: CGFloat = 6, gap: CGFloat = 3
        let w = CGFloat(n) * (bw + gap) + gap, h: CGFloat = 14
        let box = CGRect(x: (bounds.midX - w / 2).rounded(), y: bounds.maxY - h - 4, width: w, height: h)
        UIColor(white: 0, alpha: 0.6).setFill()
        UIBezierPath(roundedRect: box.insetBy(dx: -3, dy: -2), cornerRadius: 3).fill()
        var lit: Int?
        var color = UIColor.systemGreen
        if let t = tone {
            let d = t - pitch
            lit = min(max(Int((d / 10).rounded()) + n / 2, 0), n - 1)
            color = abs(d) <= 10 ? .systemGreen : abs(d) <= 30 ? .systemYellow : .systemRed
        }
        for i in 0..<n {
            let r = CGRect(x: box.minX + gap + CGFloat(i) * (bw + gap), y: box.minY + 1, width: bw, height: h - 2)
            if i == lit {
                color.setFill()
            } else {
                UIColor(white: i == n / 2 ? 0.55 : 0.3, alpha: 1).setFill()
            }
            UIBezierPath(roundedRect: r, cornerRadius: 1).fill()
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
