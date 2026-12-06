import AppKit

/// Turns scroll-wheel and trackpad events into whole tuning steps.
/// Positive = the wheel turned up / fingers moved up = frequency up,
/// whatever the "natural scrolling" setting.
struct ScrollStepper {
    private var accumulator: CGFloat = 0
    /// Trackpad distance (points) per step.
    var pointsPerStep: CGFloat = 12

    @MainActor
    mutating func steps(for event: NSEvent) -> Int {
        var dy = event.scrollingDeltaY
        if event.isDirectionInvertedFromDevice { dy = -dy }
        if event.hasPreciseScrollingDeltas {
            accumulator += dy
            let n = Int(accumulator / pointsPerStep)
            accumulator -= CGFloat(n) * pointsPerStep
            return n
        }
        if dy > 0 { return 1 }
        if dy < 0 { return -1 }
        return 0
    }
}
