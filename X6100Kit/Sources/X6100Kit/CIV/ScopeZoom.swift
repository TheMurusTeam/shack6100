/// Zoom of the radio's scope (and of the scope frames it sends): 1, 2, 4
/// or 8, a 100 kHz span divided by it. Kept per mode by the radio.
public enum ScopeZoom {
    public static let levels = [1, 2, 4, 8]
    /// Span at zoom 1 (FULL_BW in the firmware).
    public static let fullSpan = 100_000

    /// Like the firmware's zoom_validate: the power of two not above `z`,
    /// at most 8.
    public static func validate(_ z: Int) -> Int {
        levels.last { $0 <= max(z, 1) } ?? 1
    }

    /// The zoom a scope frame was taken with, from its span.
    public static func zoom(of frame: ScopeFrame) -> Int? {
        guard frame.span > 0 else { return nil }
        let z = Int((Double(fullSpan) / Double(frame.span)).rounded())
        return levels.contains(z) ? z : nil
    }
}
