import Foundation

/// Maps frequencies to horizontal positions for the spectrum and waterfall.
public struct ScopeGeometry: Equatable, Sendable {
    public var lower: Int
    public var upper: Int

    public init(lower: Int, upper: Int) {
        self.lower = lower
        self.upper = upper
    }

    public var span: Int { upper - lower }

    public func x(for frequency: Int, width: CGFloat) -> CGFloat? {
        guard span > 0, frequency >= lower, frequency <= upper else { return nil }
        return CGFloat(Double(frequency - lower) / Double(span)) * width
    }

    public func frequency(atX x: CGFloat, width: CGFloat) -> Int {
        guard width > 0 else { return lower }
        let fraction = min(max(Double(x / width), 0), 1)
        return lower + Int((fraction * Double(span)).rounded())
    }
}
