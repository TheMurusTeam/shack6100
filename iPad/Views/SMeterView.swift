import UIKit
import X6100Kit

/// Analog meter: the Mac's SMeterView for UIKit (same scales, needles and
/// colours; y grows downwards here).
///
/// Receive: S-meter, a needle on an arc, S1…S9 then +20/+40/+60 dB in red,
/// with the radio's peak hold (1.5 s, then falls). S1 = -121 dBm, S9 =
/// -73 dBm, 6 dB per unit; the S part takes 60% of the arc.
///
/// Transmit (`transmit` set, from 7E 04): the arc becomes a power meter
/// (0–5 W on the first half, 5–10 W up to 5/6, the rest red), the peak
/// marker shows the peak power, and two small round meters appear in the
/// bottom corners: SWR (left) and ALC (right).
///
/// The needles move like a real meter: quickly up, more slowly down.
final class SMeterView: UIView {
    // Style (Attributes inspector).
    @IBInspectable var faceColor: UIColor? { didSet { setNeedsDisplay() } }
    @IBInspectable var scaleColor: UIColor = .label { didSet { setNeedsDisplay() } }
    @IBInspectable var overScaleColor: UIColor = .systemRed { didSet { setNeedsDisplay() } }
    @IBInspectable var midScaleColor: UIColor = .systemYellow { didSet { setNeedsDisplay() } }
    @IBInspectable var goodScaleColor: UIColor = .systemGreen { didSet { setNeedsDisplay() } }
    @IBInspectable var needleColor: UIColor = .systemOrange { didSet { setNeedsDisplay() } }
    @IBInspectable var peakColor: UIColor = UIColor.systemRed.withAlphaComponent(0.8) { didSet { setNeedsDisplay() } }
    @IBInspectable var showPeak: Bool = true { didSet { setNeedsDisplay() } }
    @IBInspectable var showReadout: Bool = true { didSet { setNeedsDisplay() } }
    @IBInspectable var labelFontSize: CGFloat = 11 { didSet { setNeedsDisplay() } }
    @IBInspectable var readoutFontSize: CGFloat = 13 { didSet { setNeedsDisplay() } }
    @IBInspectable var needleWidth: CGFloat = 1.8 { didSet { setNeedsDisplay() } }
    /// Half of the main arc, degrees either side of vertical.
    @IBInspectable var arcHalfSpan: CGFloat = 28 { didSet { setNeedsDisplay() } }
    /// Small meters: radius in points (0 = automatic, 19% of the height).
    @IBInspectable var miniRadius: CGFloat = 0 { didSet { setNeedsDisplay() } }
    @IBInspectable var miniFrameColor: UIColor = UIColor(white: 0.6, alpha: 1) { didSet { setNeedsDisplay() } }
    @IBInspectable var miniFaceColor: UIColor? { didSet { setNeedsDisplay() } }
    @IBInspectable var miniFontSize: CGFloat = 9 { didSet { setNeedsDisplay() } }
    @IBInspectable var alcRedFrom: CGFloat = 5 { didSet { setNeedsDisplay() } }

    /// Level in dBm, nil when not connected (needle at rest).
    var level: Double? {
        didSet { if transmit == nil { updateTargets() } }
    }

    /// Transmit meters while the radio transmits, nil in receive.
    var transmit: TXMeter? {
        didSet {
            if (transmit == nil) != (oldValue == nil) {
                main.peak = nil          // another scale: its peak does not carry over
                setNeedsDisplay()
            }
            updateTargets()
        }
    }

    /// Needle ballistics on the 0…1 position along the arc.
    private struct Needle {
        var target: CGFloat = 0
        var shown: CGFloat = 0
        var peak: CGFloat?
        var peakTime = 0.0

        /// Returns whether it moved enough to redraw.
        mutating func step(dt: Double, now: Double, holdPeak: Bool) -> Bool {
            let old = shown, oldPeak = peak
            let tau = target > shown ? SMeterView.attack : SMeterView.release
            shown += (target - shown) * CGFloat(1 - exp(-dt / tau))
            if holdPeak {
                if peak == nil || shown >= peak! {
                    peak = shown
                    peakTime = now
                } else if now - peakTime > SMeterView.peakHold {
                    peak = max(peak! - CGFloat(SMeterView.peakFall * dt), shown)
                }
            } else {
                peak = nil
            }
            return abs(shown - old) > 0.0003 || peak != oldPeak
        }
    }

    private var main = Needle()
    private var swrNeedle = Needle()
    private var alcNeedle = Needle()
    private var lastTick = 0.0
    private var displayLink: CADisplayLink?

    fileprivate nonisolated static let attack = 0.05
    fileprivate nonisolated static let release = 0.30
    fileprivate nonisolated static let peakHold = 1.5
    fileprivate nonisolated static let peakFall = 0.2

    private static let majorTick: CGFloat = 7
    private static let minorTick: CGFloat = 4
    private static let miniHalfSpan: CGFloat = 55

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

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frameTick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func now() -> Double { ProcessInfo.processInfo.systemUptime }

    private func updateTargets() {
        if let tx = transmit {
            main.target = Self.powerFraction(tx.power)
            swrNeedle.target = Self.swrFraction(tx.swr)
            alcNeedle.target = Self.alcFraction(tx.alc)
        } else {
            main.target = level.map { Self.fraction($0) } ?? 0
            if level == nil { main.peak = nil }
        }
    }

    @objc private func frameTick() {
        let t = now()
        let dt = lastTick == 0 ? 1.0 / 60 : min(t - lastTick, 0.1)
        lastTick = t
        let holdPeak = showPeak && (transmit != nil || level != nil)
        var moved = main.step(dt: dt, now: t, holdPeak: holdPeak)
        if transmit != nil {
            moved = swrNeedle.step(dt: dt, now: t, holdPeak: false) || moved
            moved = alcNeedle.step(dt: dt, now: t, holdPeak: false) || moved
        }
        if moved { setNeedsDisplay() }
    }

    // MARK: Scales (0…1 along the arc)

    private static func fraction(_ dBm: Double) -> CGFloat {
        let sPart = 0.6
        if dBm <= SMeter.s9 {
            return CGFloat(max(dBm - SMeter.floor, 0) / (SMeter.s9 - SMeter.floor) * sPart)
        }
        return CGFloat(sPart + min((dBm - SMeter.s9) / 60, 1) * (1 - sPart))
    }

    static func powerFraction(_ watts: Double) -> CGFloat {
        let w = max(watts, 0)
        if w <= 5 { return CGFloat(w / 10) }
        if w <= 10 { return CGFloat(0.5 + (w - 5) / 5 / 3) }
        return CGFloat(5.0 / 6 + min(w - 10, 3) / 3 / 6)
    }

    static func swrFraction(_ swr: Double) -> CGFloat {
        let s = max(swr, 1)
        if s <= 1.5 { return CGFloat((s - 1) / 0.5 * 0.3) }
        if s <= 2 { return CGFloat(0.3 + (s - 1.5) / 0.5 * 0.2) }
        if s <= 3 { return CGFloat(0.5 + (s - 2) * 0.25) }
        return CGFloat(0.75 + 0.25 * (1 - 3 / s))
    }

    static func alcFraction(_ alc: Double) -> CGFloat { CGFloat(min(max(alc, 0), 10) / 10) }

    // MARK: Geometry

    /// Angles as on the Mac (degrees counter-clockwise from the right, y
    /// up); `point` turns them into UIKit coordinates.
    private struct Geometry {
        var pivot: CGPoint
        var radius: CGFloat
        var halfSpan: CGFloat

        func angle(_ fraction: CGFloat) -> CGFloat { 90 + halfSpan - fraction * 2 * halfSpan }

        func point(_ fraction: CGFloat, _ r: CGFloat) -> CGPoint {
            let a = angle(fraction) * .pi / 180
            return CGPoint(x: pivot.x + cos(a) * r, y: pivot.y - sin(a) * r)
        }
    }

    private var geometry: Geometry {
        // The pivot may sit below the view, as on a real meter. Above the
        // arc: the ticks and the labels.
        let lineHeight = labelFontSize * 1.2
        let span = min(max(arcHalfSpan, 10), 80)
        let r = max(bounds.width * 0.40 / sin(span * .pi / 180), 10)
        let pivotY = bounds.minY + r + Self.majorTick + lineHeight * 1.2 + 2
        return Geometry(pivot: CGPoint(x: bounds.midX, y: pivotY), radius: r, halfSpan: span)
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        ctx.clip(to: bounds)

        if let faceColor {
            faceColor.setFill()
            UIBezierPath(roundedRect: bounds, cornerRadius: 6).fill()
        }

        let g = geometry
        let font = UIFont.monospacedDigitSystemFont(ofSize: labelFontSize, weight: .medium)
        if transmit != nil {
            drawPowerScale(g, font)
        } else {
            drawSScale(g, font)
        }

        if showPeak, let peak = main.peak {
            let p = UIBezierPath()
            p.move(to: g.point(peak, g.radius - 10))
            p.addLine(to: g.point(peak, g.radius))
            p.lineWidth = 3
            p.lineCapStyle = .round
            peakColor.setStroke()
            p.stroke()
        }

        needle(g, main.shown, length: (g.radius + 3) / g.radius, width: needleWidth)

        if let tx = transmit {
            let r = max(miniRadius > 0 ? miniRadius : bounds.height * 0.19, 8)
            let inset: CGFloat = 2
            drawMini(center: CGPoint(x: bounds.minX + inset + r, y: bounds.maxY - inset - r), radius: r,
                     name: "SWR", value: tx.swr < 1 ? "–" : String(format: "%.1f", tx.swr),
                     needle: swrNeedle.shown, zones: [(0, 0.3, goodScaleColor), (0.3, 0.5, midScaleColor), (0.5, 1, overScaleColor)],
                     labels: [(0, "1"), (0.5, "2"), (0.75, "3"), (1, "∞")])
            let red = Self.alcFraction(Double(alcRedFrom))
            drawMini(center: CGPoint(x: bounds.maxX - inset - r, y: bounds.maxY - inset - r), radius: r,
                     name: "ALC", value: String(format: "%.1f", tx.alc),
                     needle: alcNeedle.shown, zones: [(0, red, scaleColor), (red, 1, overScaleColor)],
                     labels: [(0, "0"), (0.5, "5"), (1, "10")])
        } else if showReadout, let level {
            let text = SMeter.label(dBm: level) as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: readoutFontSize, weight: .semibold),
                .foregroundColor: level > SMeter.s9 + 0.5 ? overScaleColor : scaleColor,
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: bounds.maxX - size.width - 4, y: bounds.maxY - size.height - 2), withAttributes: attributes)
        }

        ctx.restoreGState()
    }

    private func drawSScale(_ g: Geometry, _ font: UIFont) {
        let s9 = Self.fraction(SMeter.s9)
        arc(g, from: 0, to: s9, color: scaleColor, width: 1.5)
        arc(g, from: s9, to: 1, color: overScaleColor, width: 3)
        for unit in 1...9 {
            let dBm = SMeter.s1 + Double(unit - 1) * SMeter.dbPerSUnit
            let major = unit % 2 == 1
            tick(g, Self.fraction(dBm), points: major ? Self.majorTick : Self.minorTick, color: scaleColor)
            if major { label(g, Self.fraction(dBm), unit == 1 ? "S1" : "\(unit)", font, scaleColor) }
        }
        for over in stride(from: 10, through: 40, by: 10) {
            let f = Self.fraction(SMeter.s9 + Double(over))
            let major = over % 20 == 0
            tick(g, f, points: major ? Self.majorTick : Self.minorTick, color: overScaleColor)
            if major { label(g, f, "+\(over)", font, overScaleColor) }
        }
    }

    private func drawPowerScale(_ g: Geometry, _ font: UIFont) {
        let five = Self.powerFraction(5), ten = Self.powerFraction(10)
        arc(g, from: 0, to: five, color: scaleColor, width: 1.5)
        arc(g, from: five, to: ten, color: midScaleColor, width: 2.2)
        arc(g, from: ten, to: 1, color: overScaleColor, width: 3)
        for w in 0...10 {
            let f = Self.powerFraction(Double(w))
            let color = w <= 5 ? scaleColor : midScaleColor
            let numbered = w <= 6 || w == 8 || w == 10
            tick(g, f, points: numbered ? Self.majorTick : Self.minorTick, color: color)
            if numbered { label(g, f, "\(w)", font, color) }
        }
    }

    private func drawMini(center c: CGPoint, radius r: CGFloat, name: String, value: String,
                          needle f: CGFloat, zones: [(CGFloat, CGFloat, UIColor)], labels: [(CGFloat, String)]) {
        let circle = UIBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        if let miniFaceColor {
            miniFaceColor.setFill()
            circle.fill()
        }
        miniFrameColor.setStroke()
        circle.lineWidth = 1
        circle.stroke()

        // Pivot below the centre; the arc in the upper part of the circle.
        let g = Geometry(pivot: CGPoint(x: c.x, y: c.y + r * 0.3), radius: r * 0.68, halfSpan: Self.miniHalfSpan)
        for (f0, f1, color) in zones { arc(g, from: f0, to: f1, color: color, width: max(1.2, r * 0.07)) }
        let font = UIFont.monospacedDigitSystemFont(ofSize: miniFontSize, weight: .medium)
        for (f, text) in labels {
            tick(g, f, length: 0.18, color: scaleColor)
            if r >= 26 {
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: scaleColor]
                let s = text as NSString
                let size = s.size(withAttributes: attributes)
                let p = g.point(f, g.radius * 1.18 + size.height * 0.6)
                s.draw(at: CGPoint(x: p.x - size.width / 2, y: p.y - size.height / 2), withAttributes: attributes)
            }
        }
        needle(g, f, length: 1.05, width: max(1, needleWidth * 0.8))
        UIBezierPath(ovalIn: CGRect(x: g.pivot.x - 1.5, y: g.pivot.y - 1.5, width: 3, height: 3)).fill()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: miniFontSize, weight: .medium),
            .foregroundColor: scaleColor,
        ]
        let text = "\(name) \(value)" as NSString
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: c.x - size.width / 2, y: c.y + r * 0.82 - size.height), withAttributes: attributes)
    }

    private func needle(_ g: Geometry, _ f: CGFloat, length: CGFloat, width: CGFloat) {
        let path = UIBezierPath()
        path.move(to: g.pivot)
        path.addLine(to: g.point(f, g.radius * length))
        path.lineWidth = width
        path.lineCapStyle = .round
        needleColor.setStroke()
        needleColor.setFill()
        path.stroke()
    }

    /// From f0 to f1 along the arc (left to right on screen).
    private func arc(_ g: Geometry, from f0: CGFloat, to f1: CGFloat, color: UIColor, width: CGFloat) {
        // The Mac's angle a is −a in UIKit; growing fractions go clockwise.
        let a0 = -g.angle(f0) * .pi / 180, a1 = -g.angle(f1) * .pi / 180
        let path = UIBezierPath(arcCenter: g.pivot, radius: g.radius, startAngle: a0, endAngle: a1, clockwise: true)
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    private func tick(_ g: Geometry, _ f: CGFloat, length: CGFloat, color: UIColor) {
        let path = UIBezierPath()
        path.move(to: g.point(f, g.radius))
        path.addLine(to: g.point(f, g.radius * (1 + length)))
        path.lineWidth = 1.2
        color.setStroke()
        path.stroke()
    }

    private func tick(_ g: Geometry, _ f: CGFloat, points: CGFloat, color: UIColor) {
        tick(g, f, length: points / g.radius, color: color)
    }

    private func label(_ g: Geometry, _ f: CGFloat, _ text: String, _ font: UIFont, _ color: UIColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let s = text as NSString
        let size = s.size(withAttributes: attributes)
        let p = g.point(f, g.radius + Self.majorTick + size.height * 0.6)
        s.draw(at: CGPoint(x: p.x - size.width / 2, y: p.y - size.height / 2), withAttributes: attributes)
    }
}
