import AppKit
import X6100Kit

/// Analog meter of the radio panel.
///
/// Receive: S-meter, a needle on an arc, S1…S9 then +20/+40/+60 dB in red,
/// with the radio's peak hold (1.5 s, then falls). The scale follows the
/// firmware (S1 = -121 dBm, S9 = -73 dBm, 6 dB per unit); the S part takes
/// 60% of the arc, the 60 dB over S9 the rest, as on most analog meters.
///
/// Transmit (`transmit` set, from 7E 04): the same arc becomes a power
/// meter, not linear so the usual powers get room: 0–5 W on the first
/// half (a tick a watt), 5–10 W up to 5/6 in `midScaleColor`, the rest
/// red without numbers (full scale 13 W). The peak marker then shows the
/// peak power (PEP in SSB). Two small round meters appear in the bottom
/// corners: SWR (left) and ALC (right).
///
/// The needles move like a real meter: quickly up, more slowly down.
/// Every colour and size is adjustable in the XIB.
final class SMeterView: NSView {
    // Style (Attributes inspector).
    @IBInspectable var faceColor: NSColor? { didSet { needsDisplay = true } }
    @IBInspectable var scaleColor: NSColor = .labelColor { didSet { needsDisplay = true } }
    @IBInspectable var overScaleColor: NSColor = .systemRed { didSet { needsDisplay = true } }
    /// Power 5–10 W, SWR 1.5–2.
    @IBInspectable var midScaleColor: NSColor = .systemYellow { didSet { needsDisplay = true } }
    /// SWR up to 1.5.
    @IBInspectable var goodScaleColor: NSColor = .systemGreen { didSet { needsDisplay = true } }
    @IBInspectable var needleColor: NSColor = .systemOrange { didSet { needsDisplay = true } }
    @IBInspectable var peakColor: NSColor = NSColor.systemRed.withAlphaComponent(0.8) { didSet { needsDisplay = true } }
    @IBInspectable var showPeak: Bool = true { didSet { needsDisplay = true } }
    @IBInspectable var showReadout: Bool = true { didSet { needsDisplay = true } }
    @IBInspectable var labelFontSize: CGFloat = 10 { didSet { needsDisplay = true } }
    @IBInspectable var readoutFontSize: CGFloat = 11 { didSet { needsDisplay = true } }
    @IBInspectable var needleWidth: CGFloat = 1.5 { didSet { needsDisplay = true } }
    /// Half of the main arc, degrees either side of vertical. Smaller: a
    /// wider radius, a flatter arc, more room below it (for the SWR and
    /// ALC meters in transmit).
    @IBInspectable var arcHalfSpan: CGFloat = 28 { didSet { needsDisplay = true } }
    /// Small meters: radius in points (0 = automatic, 19% of the view's
    /// height), frame colour, font size, and the ALC value where its red
    /// zone starts. The scale numbers appear from a radius of 26 points.
    @IBInspectable var miniRadius: CGFloat = 0 { didSet { needsDisplay = true } }
    @IBInspectable var miniFrameColor: NSColor = NSColor(calibratedWhite: 0.6, alpha: 1) { didSet { needsDisplay = true } }
    @IBInspectable var miniFaceColor: NSColor? { didSet { needsDisplay = true } }
    @IBInspectable var miniFontSize: CGFloat = 8 { didSet { needsDisplay = true } }
    @IBInspectable var alcRedFrom: CGFloat = 5 { didSet { needsDisplay = true } }

    /// Level in dBm, nil when not connected (needle at rest).
    var level: Double? {
        didSet { if transmit == nil { updateTargets() } }
    }

    /// Transmit meters while the radio transmits, nil in receive.
    var transmit: TXMeter? {
        didSet {
            if (transmit == nil) != (oldValue == nil) {
                // Another scale: its peak does not carry over.
                main.peak = nil
                needsDisplay = true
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
    private var timer: Timer?

    fileprivate nonisolated static let attack = 0.05      // s, time constant going up
    fileprivate nonisolated static let release = 0.30     // s, going down
    fileprivate nonisolated static let peakHold = 1.5     // s, as METER_PEAK_HOLD
    fileprivate nonisolated static let peakFall = 0.2     // arc fraction per second after the hold

    /// Main scale: tick lengths and the gap to the labels, in points (not
    /// proportional to the radius, so a wide radius does not push the
    /// labels up).
    private static let majorTick: CGFloat = 7
    private static let minorTick: CGFloat = 4
    /// Half of the small meters' arc.
    private static let miniHalfSpan: CGFloat = 55

    override var isOpaque: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.tick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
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

    private func tick() {
        let t = now()
        let dt = lastTick == 0 ? 1.0 / 60 : min(t - lastTick, 0.1)
        lastTick = t
        let holdPeak = showPeak && (transmit != nil || level != nil)
        var moved = main.step(dt: dt, now: t, holdPeak: holdPeak)
        if transmit != nil {
            moved = swrNeedle.step(dt: dt, now: t, holdPeak: false) || moved
            moved = alcNeedle.step(dt: dt, now: t, holdPeak: false) || moved
        }
        if moved { needsDisplay = true }
    }

    // MARK: Scales (0…1 along the arc)

    /// S-meter.
    private static func fraction(_ dBm: Double) -> CGFloat {
        let sPart = 0.6
        if dBm <= SMeter.s9 {
            return CGFloat(max(dBm - SMeter.floor, 0) / (SMeter.s9 - SMeter.floor) * sPart)
        }
        return CGFloat(sPart + min((dBm - SMeter.s9) / 60, 1) * (1 - sPart))
    }

    /// Power: 0–5 W on the first half, 5–10 W up to 5/6, 10–13 W the rest.
    static func powerFraction(_ watts: Double) -> CGFloat {
        let w = max(watts, 0)
        if w <= 5 { return CGFloat(w / 10) }
        if w <= 10 { return CGFloat(0.5 + (w - 5) / 5 / 3) }
        return CGFloat(5.0 / 6 + min(w - 10, 3) / 3 / 6)
    }

    /// SWR: 1, 1.5, 2, 3 at 0, 0.3, 0.5, 0.75, then towards ∞ at 1, as on
    /// SWR meters. 0 (no measure yet) reads as 1.
    static func swrFraction(_ swr: Double) -> CGFloat {
        let s = max(swr, 1)
        if s <= 1.5 { return CGFloat((s - 1) / 0.5 * 0.3) }
        if s <= 2 { return CGFloat(0.3 + (s - 1.5) / 0.5 * 0.2) }
        if s <= 3 { return CGFloat(0.5 + (s - 2) * 0.25) }
        return CGFloat(0.75 + 0.25 * (1 - 3 / s))
    }

    static func alcFraction(_ alc: Double) -> CGFloat { CGFloat(min(max(alc, 0), 10) / 10) }

    // MARK: Geometry

    private struct Geometry {
        var pivot: NSPoint
        var radius: CGFloat
        var halfSpan: CGFloat

        func point(_ fraction: CGFloat, _ r: CGFloat) -> NSPoint {
            let a = (90 + halfSpan - fraction * 2 * halfSpan) * .pi / 180
            return NSPoint(x: pivot.x + cos(a) * r, y: pivot.y + sin(a) * r)
        }
    }

    private var geometry: Geometry {
        // The pivot may sit below the view, as on a real meter, where it is
        // hidden. Above the arc: ticks (to 1.12 r) and the labels.
        // The arc spans 80% of the width; above it the ticks and the labels.
        let lineHeight = labelFontSize * 1.2
        let span = min(max(arcHalfSpan, 10), 80)
        let r = max(bounds.width * 0.40 / sin(span * .pi / 180), 10)
        let pivotY = bounds.maxY - (r + Self.majorTick + lineHeight * 1.2 + 2)
        return Geometry(pivot: NSPoint(x: bounds.midX, y: pivotY), radius: r, halfSpan: span)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()

        if let faceColor {
            faceColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }

        let g = geometry
        let font = NSFont.monospacedDigitSystemFont(ofSize: labelFontSize, weight: .medium)
        if transmit != nil {
            drawPowerScale(g, font)
        } else {
            drawSScale(g, font)
        }

        // Peak marker.
        if showPeak, let peak = main.peak {
            let p = NSBezierPath()
            p.move(to: g.point(peak, g.radius - 10))
            p.line(to: g.point(peak, g.radius))
            p.lineWidth = 3
            p.lineCapStyle = .round
            peakColor.setStroke()
            p.stroke()
        }

        // Needle.
        needle(g, main.shown, length: (g.radius + 3) / g.radius, width: needleWidth)

        if let tx = transmit {
            let r = max(miniRadius > 0 ? miniRadius : bounds.height * 0.19, 8)
            let inset: CGFloat = 2
            drawMini(center: NSPoint(x: bounds.minX + inset + r, y: bounds.minY + inset + r), radius: r,
                     name: "SWR", value: tx.swr < 1 ? "–" : String(format: "%.1f", tx.swr),
                     needle: swrNeedle.shown, zones: [(0, 0.3, goodScaleColor), (0.3, 0.5, midScaleColor), (0.5, 1, overScaleColor)],
                     labels: [(0, "1"), (0.5, "2"), (0.75, "3"), (1, "∞")])
            let red = Self.alcFraction(Double(alcRedFrom))
            drawMini(center: NSPoint(x: bounds.maxX - inset - r, y: bounds.minY + inset + r), radius: r,
                     name: "ALC", value: String(format: "%.1f", tx.alc),
                     needle: alcNeedle.shown, zones: [(0, red, scaleColor), (red, 1, overScaleColor)],
                     labels: [(0, "0"), (0.5, "5"), (1, "10")])
        } else if showReadout, let level {
            let text = SMeter.label(dBm: level) as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: readoutFontSize, weight: .semibold),
                .foregroundColor: level > SMeter.s9 + 0.5 ? overScaleColor : scaleColor,
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: bounds.maxX - size.width - 4, y: bounds.minY + 2), withAttributes: attributes)
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawSScale(_ g: Geometry, _ font: NSFont) {
        let s9 = Self.fraction(SMeter.s9)
        // Arc: normal up to S9, red over it.
        arc(g, from: 0, to: s9, color: scaleColor, width: 1.5)
        arc(g, from: s9, to: 1, color: overScaleColor, width: 3)
        // Ticks: every S unit and every 10 dB over S9; labels on odd units.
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

    private func drawPowerScale(_ g: Geometry, _ font: NSFont) {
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

    /// A small round meter: frame, coloured arc, needle, name and value.
    private func drawMini(center c: NSPoint, radius r: CGFloat, name: String, value: String,
                          needle f: CGFloat, zones: [(CGFloat, CGFloat, NSColor)], labels: [(CGFloat, String)]) {
        let circle = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        if let miniFaceColor {
            miniFaceColor.setFill()
            circle.fill()
        }
        miniFrameColor.setStroke()
        circle.lineWidth = 1
        circle.stroke()

        // Pivot below the centre; the arc in the upper part of the circle.
        let g = Geometry(pivot: NSPoint(x: c.x, y: c.y - r * 0.3), radius: r * 0.68, halfSpan: Self.miniHalfSpan)
        for (f0, f1, color) in zones { arc(g, from: f0, to: f1, color: color, width: max(1.2, r * 0.07)) }
        // Scale numbers only when there is room for them.
        let font = NSFont.monospacedDigitSystemFont(ofSize: miniFontSize, weight: .medium)
        for (f, text) in labels {
            tick(g, f, length: 0.18, color: scaleColor)
            if r >= 26 {
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: scaleColor]
                let s = text as NSString
                let size = s.size(withAttributes: attributes)
                let p = g.point(f, g.radius * 1.18 + size.height * 0.6)
                s.draw(at: NSPoint(x: p.x - size.width / 2, y: p.y - size.height / 2), withAttributes: attributes)
            }
        }
        needle(g, f, length: 1.05, width: max(1, needleWidth * 0.8))
        NSBezierPath(ovalIn: NSRect(x: g.pivot.x - 1.5, y: g.pivot.y - 1.5, width: 3, height: 3)).fill()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: miniFontSize, weight: .medium),
            .foregroundColor: scaleColor,
        ]
        let text = "\(name) \(value)" as NSString
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: c.x - size.width / 2, y: c.y - r * 0.82), withAttributes: attributes)
    }

    private func needle(_ g: Geometry, _ f: CGFloat, length: CGFloat, width: CGFloat) {
        let path = NSBezierPath()
        path.move(to: g.pivot)
        path.line(to: g.point(f, g.radius * length))
        path.lineWidth = width
        path.lineCapStyle = .round
        needleColor.setStroke()
        needleColor.setFill()
        path.stroke()
    }

    private func arc(_ g: Geometry, from f0: CGFloat, to f1: CGFloat, color: NSColor, width: CGFloat) {
        let path = NSBezierPath()
        let a0 = 90 + g.halfSpan - f0 * 2 * g.halfSpan
        let a1 = 90 + g.halfSpan - f1 * 2 * g.halfSpan
        path.appendArc(withCenter: g.pivot, radius: g.radius, startAngle: a0, endAngle: a1, clockwise: true)
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    private func tick(_ g: Geometry, _ f: CGFloat, length: CGFloat, color: NSColor) {
        let path = NSBezierPath()
        path.move(to: g.point(f, g.radius))
        path.line(to: g.point(f, g.radius * (1 + length)))
        path.lineWidth = 1.2
        color.setStroke()
        path.stroke()
    }

    /// A tick of the main scale, `points` long outwards.
    private func tick(_ g: Geometry, _ f: CGFloat, points: CGFloat, color: NSColor) {
        tick(g, f, length: points / g.radius, color: color)
    }

    private func label(_ g: Geometry, _ f: CGFloat, _ text: String, _ font: NSFont, _ color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let s = text as NSString
        let size = s.size(withAttributes: attributes)
        let p = g.point(f, g.radius + Self.majorTick + size.height * 0.6)
        s.draw(at: NSPoint(x: p.x - size.width / 2, y: p.y - size.height / 2), withAttributes: attributes)
    }
}
