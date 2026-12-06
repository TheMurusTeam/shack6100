/// The radio's manual notch (DNF), as 7E 02 carries it (1KO125 only).
/// The same settings as on the radio: on/off, AUTO (the base finds and
/// follows steady tones by itself), centre and width. They are global,
/// not per mode.
public struct NotchState: Equatable, Sendable {
    public var isOn: Bool
    public var isAuto: Bool
    /// Audio Hz from the dial, 100…3000.
    public var center: Int
    /// The radio's DNF width setting, 10…100 Hz. The radio's spectrum
    /// draws the notch from center − width to center + width.
    public var width: Int

    public init(isOn: Bool, isAuto: Bool, center: Int, width: Int) {
        self.isOn = isOn
        self.isAuto = isAuto
        self.center = center
        self.width = width
    }

    // Ranges of the firmware's parameters and the steps of the radio's
    // encoders (settings_manager.h, controls.cpp).
    public static let centerRange = 100...3000
    public static let centerStep = 50
    public static let widthRange = 10...100
    public static let widthStep = 5

    /// Centre snapped to the radio's step and kept in range.
    public static func snapCenter(_ hz: Int) -> Int {
        snap(hz, step: centerStep, range: centerRange)
    }

    /// Width snapped to the radio's step and kept in range.
    public static func snapWidth(_ hz: Int) -> Int {
        snap(hz, step: widthStep, range: widthRange)
    }

    private static func snap(_ v: Int, step: Int, range: ClosedRange<Int>) -> Int {
        let s = Int((Double(v) / Double(step)).rounded()) * step
        return min(max(s, range.lowerBound), range.upperBound)
    }

    /// Whether the radio shows the notch for `mode` (spectrum.c,
    /// update_dnf): on, not AUTO (its place is not known), not AM/NFM.
    public func isShown(in mode: OperatingMode?) -> Bool {
        guard isOn, !isAuto, let mode else { return false }
        return mode != .am && mode != .nfm
    }

    /// The notch's audio range as the radio draws it.
    public var audioRange: ClosedRange<Int> { (center - width)...(center + width) }
}
