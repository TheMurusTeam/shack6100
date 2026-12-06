import AppKit

/// The dial: shows the frequency as MM.kkk.hhh and tunes the digit under
/// the pointer with the scroll wheel or the trackpad.
final class FrequencyView: NSView {
    var frequency: Int? { didSet { if frequency != oldValue { needsDisplay = true } } }
    var isEnabled = true { didSet { needsDisplay = true } }
    /// Called with the new frequency when the user turns a digit.
    var onChange: ((Int) -> Void)?

    // Style, adjustable in the XIB (Attributes inspector).
    @IBInspectable var fontSize: CGFloat = 34 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    @IBInspectable var textColor: NSColor = .labelColor { didSet { needsDisplay = true } }
    @IBInspectable var disabledTextColor: NSColor = .tertiaryLabelColor { didSet { needsDisplay = true } }
    @IBInspectable var highlightColor: NSColor = NSColor.controlAccentColor.withAlphaComponent(0.25) {
        didSet { needsDisplay = true }
    }

    /// Horizontal alignment of the digits: 0 left, 1 centre, 2 right.
    /// (A number because Interface Builder cannot show Swift enums.)
    @IBInspectable var textAlignment: Int = 0 { didSet { needsDisplay = true } }

    private var font: NSFont { NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium) }
    private static let figureSpace: Character = "\u{2007}"
    private var digitRects: [(rect: NSRect, power: Int)] = []
    private var hoveredPower: Int? { didSet { if hoveredPower != oldValue { needsDisplay = true } } }
    private var stepper = ScrollStepper()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
        toolTip = "Scroll over a digit to tune it"
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let size = (Self.format(88_888_888) as NSString).size(withAttributes: [.font: font])
        return NSSize(width: ceil(size.width) + 8, height: ceil(size.height) + 4)
    }

    /// "14.074.000", or "\u{2007}7.074.000" so the width never changes.
    static func format(_ hz: Int) -> String {
        let mhz = hz / 1_000_000
        let khz = (hz / 1_000) % 1_000
        let h = hz % 1_000
        let mhzText = mhz < 10 ? "\(figureSpace)\(mhz)" : "\(mhz)"
        return mhzText + String(format: ".%03d.%03d", khz, h)
    }

    override func draw(_ dirtyRect: NSRect) {
        digitRects.removeAll()
        let text = frequency.map(Self.format) ?? "--.---.---"
        let color: NSColor = (isEnabled && frequency != nil) ? textColor : disabledTextColor
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]

        // Power of ten of each digit slot, counted from the right.
        let chars = Array(text)
        var powers = [Int?](repeating: nil, count: chars.count)
        var power = 0
        for i in stride(from: chars.count - 1, through: 0, by: -1)
        where chars[i].isNumber || chars[i] == Self.figureSpace || chars[i] == "-" {
            powers[i] = power
            power += 1
        }

        let textWidth = chars.reduce(CGFloat(0)) {
            $0 + (String($1) as NSString).size(withAttributes: attributes).width
        }
        var x: CGFloat
        switch textAlignment {
        case 1: x = ((bounds.width - textWidth) / 2).rounded()
        case 2: x = bounds.width - textWidth - 4
        default: x = 4
        }
        for (i, ch) in chars.enumerated() {
            let s = String(ch) as NSString
            let size = s.size(withAttributes: attributes)
            if let p = powers[i] {
                let rect = NSRect(x: x, y: 0, width: size.width, height: bounds.height)
                digitRects.append((rect: rect, power: p))
                if isEnabled, frequency != nil, p == hoveredPower {
                    highlightColor.setFill()
                    NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 2), xRadius: 4, yRadius: 4).fill()
                }
            }
            s.draw(at: NSPoint(x: x, y: 2), withAttributes: attributes)
            x += size.width
        }
    }

    private func power(at event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return digitRects.first(where: { $0.rect.contains(p) })?.power
    }

    override func mouseMoved(with event: NSEvent) {
        hoveredPower = power(at: event)
    }

    override func mouseExited(with event: NSEvent) {
        hoveredPower = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard isEnabled, let f = frequency, let p = power(at: event) ?? hoveredPower else { return }
        let steps = stepper.steps(for: event)
        guard steps != 0 else { return }
        var multiplier = 1
        for _ in 0..<p { multiplier *= 10 }
        onChange?(f + steps * multiplier)
    }
}
