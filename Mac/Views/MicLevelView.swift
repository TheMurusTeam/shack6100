import AppKit

/// Microphone level while transmitting: a horizontal bar, green up to
/// −12 dBFS, then yellow, red from −3 dBFS, with a short peak hold.
/// Empty when not transmitting.
final class MicLevelView: NSView {
    /// Peak 0…1 (linear), as Radio reports it.
    var level: Float = 0 {
        didSet {
            let db = level > 0 ? 20 * log10(level) : -100
            let fraction = CGFloat(min(max((db - Self.floorDB) / -Self.floorDB, 0), 1))
            shown = fraction
            if fraction >= hold || CACurrentMediaTime() - holdTime > 1.5 {
                hold = fraction
                holdTime = CACurrentMediaTime()
            }
            needsDisplay = true
        }
    }

    @IBInspectable var backgroundColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.08) { didSet { needsDisplay = true } }
    @IBInspectable var frameColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.35) { didSet { needsDisplay = true } }
    @IBInspectable var lowColor: NSColor = .systemGreen { didSet { needsDisplay = true } }
    @IBInspectable var highColor: NSColor = .systemYellow { didSet { needsDisplay = true } }
    @IBInspectable var clipColor: NSColor = .systemRed { didSet { needsDisplay = true } }

    /// dBFS at the left end of the bar.
    private static let floorDB: Float = -48
    private var shown: CGFloat = 0
    private var hold: CGFloat = 0
    private var holdTime: CFTimeInterval = 0

    private func x(dB: Float, in r: NSRect) -> CGFloat {
        r.minX + r.width * CGFloat((dB - Self.floorDB) / -Self.floorDB)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2)
        backgroundColor.setFill()
        path.fill()

        let inner = r.insetBy(dx: 1.5, dy: 1.5)
        let end = inner.minX + inner.width * shown
        let yellowAt = x(dB: -12, in: inner), redAt = x(dB: -3, in: inner)
        for (from, to, color) in [(inner.minX, yellowAt, lowColor), (yellowAt, redAt, highColor), (redAt, inner.maxX, clipColor)] {
            let stop = min(to, end)
            guard stop > from else { continue }
            color.setFill()
            NSRect(x: from, y: inner.minY, width: stop - from, height: inner.height).fill()
        }
        if hold > 0 {
            let hx = inner.minX + inner.width * hold
            (hx >= redAt ? clipColor : hx >= yellowAt ? highColor : lowColor).setFill()
            NSRect(x: max(inner.minX, hx - 1), y: inner.minY, width: 2, height: inner.height).fill()
        }

        frameColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}
