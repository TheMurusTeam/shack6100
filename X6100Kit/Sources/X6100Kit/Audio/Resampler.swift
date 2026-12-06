import Foundation

/// Changes the sample rate by a ratio up/down (16000 → 12000: up 3,
/// down 4) with a polyphase low-pass FIR (windowed sinc, Blackman), cut
/// just under the lower Nyquist frequency. Exact ratio: no drift, which a
/// fax would show as slant.
public struct Resampler: Sendable {
    public let up: Int
    public let down: Int
    /// Taps per phase.
    private let taps: Int
    /// Phase p: coefficients h[p + k·up], k = 0 ..< taps.
    private let phases: [[Float]]
    /// The last `taps` input samples, newest last.
    private var history: [Float]
    /// Position of the next output in the up-sampled stream, counted from
    /// the newest input sample.
    private var t = 0

    public init(from inRate: Int, to outRate: Int, tapsPerPhase: Int = 32) {
        let g = Self.gcd(inRate, outRate)
        let up = outRate / g
        let taps = tapsPerPhase
        self.up = up
        self.taps = taps
        down = inRate / g
        let n = up * taps
        // Cut-off relative to the up-sampled rate: 90% of the lower Nyquist.
        let fc = 0.45 / Double(max(up, inRate / g))
        var h = [Double](repeating: 0, count: n)
        let mid = Double(n - 1) / 2
        for i in 0 ..< n {
            let x = Double(i) - mid
            let sinc = x == 0 ? 2 * fc : sin(2 * .pi * fc * x) / (.pi * x)
            let w = 0.42 - 0.5 * cos(2 * .pi * Double(i) / Double(n - 1)) + 0.08 * cos(4 * .pi * Double(i) / Double(n - 1))
            h[i] = sinc * w
        }
        let sum = h.reduce(0, +)
        let gain = Double(up) / sum
        var ph: [[Float]] = []
        for p in 0 ..< up {
            ph.append((0 ..< taps).map { Float(h[p + $0 * up] * gain) })
        }
        phases = ph
        history = [Float](repeating: 0, count: tapsPerPhase)
    }

    public mutating func process(_ input: [Float]) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(input.count * up / down + 2)
        for x in input {
            history.removeFirst()
            history.append(x)
            // Outputs whose up-sampled position falls within this input.
            while t < up {
                let c = phases[t]
                var acc: Float = 0
                for k in 0 ..< taps { acc += c[k] * history[taps - 1 - k] }
                out.append(acc)
                t += down
            }
            t -= up
        }
        return out
    }

    public mutating func process(_ input: [Int16]) -> [Float] {
        process(input.map { Float($0) / 32768 })
    }

    public mutating func reset() {
        history = [Float](repeating: 0, count: taps)
        t = 0
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
}
