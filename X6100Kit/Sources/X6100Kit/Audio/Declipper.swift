import Synchronization
#if canImport(Accelerate)
import Accelerate
#endif

/// Repairs the receive audio's clipped peaks.
///
/// The X6100 clips its receive audio before the codec, in the hardware
/// between the BASE and the processor, on one side only: with a high RF
/// gain the positive peaks stop at about +14,000 (of 32,768) while the
/// negative ones go on (see 1KO125-lan-audio-clipping.md). Each flattened
/// peak is a broadband tick: a faint "zz" in the background, most audible
/// with a narrow filter. The firmware cannot fix it.
///
/// The audio was band-limited by the radio's filter before it was clipped,
/// so the missing tops can be rebuilt: the clipped samples (and a few on
/// each side, where the ADC's filter smeared the edge) are replaced by the
/// signal that stays inside the filter's band and agrees with the good
/// samples around them (iterated projection, Papoulis–Gerchberg). Good
/// samples are never changed.
///
/// It works on blocks of 1024 samples, hop 512, and finishes the middle
/// half of each: about 16–48 ms of delay. On Apple platforms the FFTs are
/// Accelerate's (fast even in debug builds); elsewhere RadixFFT.
///
/// It acts only once clipping is seen: one side's typical peak (the median
/// of the extremes of the last 4 s, in 0.5 s windows) stays below the
/// other side's. The ceiling is the lower quartile of those extremes: the
/// overshoots after clipped peaks (more with a wide filter) do not move it.
/// It stays found across reconnections. Thread-safe; called on the audio
/// receiver's playback queue.
public final class Declipper: Sendable {
    /// What it is doing, for the UI.
    public struct Status: Sendable, Equatable {
        /// Clipping seen and being repaired.
        public var active: Bool
        /// The ceiling found (positive, or the negative side's, as a magnitude).
        public var ceiling: Int
        /// Samples rebuilt since the start.
        public var repaired: Int
    }

    static let blockSize = 1024
    static let hop = 512
    /// Window of the clipping detector (0.5 s), and how many are remembered.
    static let window = 8_000
    static let windows = 8
    /// Clipping starts when the other side's typical peak (the lower
    /// quartile of the windows' extremes) is this much above this side's…
    static let asymmetry: Float = 1.05
    /// …and stops when this side's typical peak is this much above the
    /// other's (an overshoot, or a wider filter, does not stop it).
    static let release: Float = 1.02
    /// Peaks below this never count as clipping.
    static let minimumCeiling: Float = 6_000
    /// Samples above this fraction of the ceiling are treated as clipped:
    /// 0.93 with a narrow filter (≤ 600 Hz), down to 0.78 with a wide one
    /// (≥ 2400 Hz). With a wide filter the clipped tops are not all at one
    /// level (seen from 11,000 to 14,000 in the recordings), and the band
    /// constrains the rebuilt samples less, so more of each peak is rebuilt;
    /// with a narrow one a low threshold rebuilds good samples worse.
    static let narrowThreshold: Float = 0.93
    static let wideThreshold: Float = 0.78
    /// Samples rebuilt on each side of a clipped run.
    static let pad = 5
    static let iterations = 10
    /// Room added to the filter's band (Hz).
    static let margin = 150.0

    private struct State {
        var enabled = true
        var low = 100.0
        var high = 3100.0
        var threshold = Declipper.wideThreshold
        /// Samples kept (index 0 = oldest kept).
        var input: [Float] = []
        /// First sample not yet handed on, and the next block's start.
        var outputFrom = 0
        var blockStart = 0
        // Detector: extremes of the current window and the last ones.
        var windowMax: Float = 0
        var windowMin: Float = 0
        var windowCount = 0
        var past: [(max: Float, min: Float)] = []
        var positiveCeiling: Float?
        var negativeCeiling: Float?
        var repaired = 0
        let projector = BandProjector(size: Declipper.blockSize)
    }

    private let state = Mutex(State())

    public init() {}

    /// On by default; off, the audio passes untouched (and at once).
    public var isEnabled: Bool {
        get { state.withLock { $0.enabled } }
        set { state.withLock { $0.enabled = newValue } }
    }

    /// The radio's filter (audio Hz): the band the signal is rebuilt in.
    public func setBand(low: Double, high: Double) {
        state.withLock { s in
            s.low = max(0, low - Self.margin)
            s.high = min(7_900, high + Self.margin)
            let t = Float(min(max((high - low - 600) / 1_800, 0), 1))
            s.threshold = Self.narrowThreshold + (Self.wideThreshold - Self.narrowThreshold) * t
        }
    }

    public var status: Status {
        state.withLock { s in
            let c = s.positiveCeiling ?? s.negativeCeiling.map { -$0 }
            return Status(active: c != nil, ceiling: Int(c ?? 0), repaired: s.repaired)
        }
    }

    public func reset() {
        state.withLock { s in
            s.input = []
            s.outputFrom = 0
            s.blockStart = 0
            s.windowMax = 0
            s.windowMin = 0
            s.windowCount = 0
            s.past = []
        }
    }

    /// The next audio; returns what is ready (fewer or more samples than
    /// given: the delay).
    public func process(_ samples: [Int16]) -> [Int16] {
        state.withLock { s in
            guard s.enabled else {
                // Hand on what was waiting, then pass through.
                var out = s.input[s.outputFrom...].map { Self.int16($0) }
                s.input = []
                s.outputFrom = 0
                s.blockStart = 0
                out += samples
                return out
            }
            for v in samples {
                let f = Float(v)
                s.input.append(f)
                Self.detect(f, &s)
            }
            var out: [Int16] = []
            let n = Self.blockSize
            while s.input.count >= s.blockStart + n {
                let from = max(s.blockStart + n / 4, s.outputFrom)
                let to = s.blockStart + 3 * n / 4
                Self.repair(&s, from: from, to: to)
                out.reserveCapacity(out.count + to - s.outputFrom)
                for i in s.outputFrom..<to { out.append(Self.int16(s.input[i])) }
                s.outputFrom = to
                s.blockStart += Self.hop
            }
            // Forget what no block needs any more.
            if s.blockStart > 0 {
                s.input.removeFirst(s.blockStart)
                s.outputFrom -= s.blockStart
                s.blockStart = 0
            }
            return out
        }
    }

    private static func int16(_ v: Float) -> Int16 {
        Int16(max(-32_767, min(32_767, v.rounded())))
    }

    /// Clipping on one side: its peaks stop at a ceiling, the other side's
    /// go clearly past it.
    private static func detect(_ v: Float, _ s: inout State) {
        s.windowMax = max(s.windowMax, v)
        s.windowMin = min(s.windowMin, v)
        s.windowCount += 1
        guard s.windowCount >= window else { return }
        s.past.append((s.windowMax, s.windowMin))
        if s.past.count > windows { s.past.removeFirst() }
        s.windowMax = 0
        s.windowMin = 0
        s.windowCount = 0
        // Whether one side is clipped: the typical peaks (medians); where:
        // the lower quartile, not pulled up by the overshoots.
        let top = median(s.past.map(\.max)), topLevel = lowQuartile(s.past.map(\.max))
        let bottom = median(s.past.map { -$0.min }), bottomLevel = lowQuartile(s.past.map { -$0.min })
        s.positiveCeiling = ceiling(s.positiveCeiling, peak: top, other: bottom).map { _ in topLevel }
        s.negativeCeiling = ceiling(s.negativeCeiling.map { -$0 }, peak: bottom, other: top).map { _ in -bottomLevel }
    }

    private static func median(_ v: [Float]) -> Float {
        let s = v.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// The lower quartile: the windows' typical extreme, not pulled up by
    /// the overshoots after clipped peaks (common with a wide filter).
    private static func lowQuartile(_ v: [Float]) -> Float {
        let s = v.sorted()
        return s.isEmpty ? 0 : s[s.count / 4]
    }

    /// One side's ceiling (as a magnitude): its typical peak while the other
    /// side's goes past it.
    private static func ceiling(_ current: Float?, peak: Float, other: Float) -> Float? {
        guard peak >= minimumCeiling else { return current }
        if current != nil {
            return peak > other * release ? nil : peak
        }
        return other > peak * asymmetry ? peak : nil
    }

    /// Rebuilds the clipped samples of `from..<to` (inside the block that
    /// starts at `blockStart`).
    private static func repair(_ s: inout State, from: Int, to: Int) {
        guard s.positiveCeiling != nil || s.negativeCeiling != nil else { return }
        let n = blockSize, start = s.blockStart
        let high = s.positiveCeiling.map { $0 * s.threshold } ?? .infinity
        let low = s.negativeCeiling.map { $0 * s.threshold } ?? -.infinity
        var bad = [Bool](repeating: false, count: n)
        var any = false
        for i in 0..<n {
            let v = s.input[start + i]
            guard v >= high || v <= low else { continue }
            for j in max(0, i - pad)...min(n - 1, i + pad) { bad[j] = true }
            if start + i + pad >= from && start + i - pad < to { any = true }
        }
        guard any else { return }

        // Bins kept: the filter's band (and its mirror).
        let binHz = 16_000.0 / Double(n)
        let k0 = max(0, Int((s.low / binHz).rounded(.down)))
        let k1 = min(n / 2 - 1, Int((s.high / binHz).rounded(.up)))
        var keep = [Bool](repeating: false, count: n)
        if k0 <= k1 {
            for k in k0...k1 { keep[k] = true; keep[(n - k) % n] = true }
        }
        let block = Array(s.input[start..<(start + n)])
        let rebuilt = s.projector.rebuild(block, bad: bad, keep: keep, iterations: iterations)
        for i in max(0, from - start)..<min(n, to - start) where bad[i] {
            s.input[start + i] = rebuilt[i]
            s.repaired += 1
        }
    }
}

/// The iterated projection: the block band-limited to `keep`, the samples
/// not `bad` put back, again and again.
final class BandProjector {
    let size: Int
    #if canImport(Accelerate)
    private let forward: OpaquePointer
    private let inverse: OpaquePointer
    #else
    private let fft: RadixFFT
    #endif

    init(size: Int) {
        self.size = size
        #if canImport(Accelerate)
        forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD)!
        inverse = vDSP_DFT_zop_CreateSetup(forward, vDSP_Length(size), .INVERSE)!
        #else
        fft = RadixFFT(size: size)
        #endif
    }

    deinit {
        #if canImport(Accelerate)
        vDSP_DFT_DestroySetup(inverse)
        vDSP_DFT_DestroySetup(forward)
        #endif
    }

    func rebuild(_ block: [Float], bad: [Bool], keep: [Bool], iterations: Int) -> [Float] {
        let n = size
        #if canImport(Accelerate)
        // mask: 1/n on the kept bins (the inverse is not scaled); badMask
        // 1 where samples are rebuilt; good: the samples kept, 0 elsewhere.
        let mask = keep.map { $0 ? 1 / Float(n) : 0 }
        let badMask = bad.map { $0 ? Float(1) : 0 }
        var good = [Float](repeating: 0, count: n)
        for i in 0..<n where !bad[i] { good[i] = block[i] }
        let zeros = [Float](repeating: 0, count: n)
        var z = block
        var re = zeros, im = zeros, zi = zeros
        let count = vDSP_Length(n)
        z.withUnsafeMutableBufferPointer { zb in
            re.withUnsafeMutableBufferPointer { rb in
                im.withUnsafeMutableBufferPointer { ib in
                    zi.withUnsafeMutableBufferPointer { zib in
                        let zp = zb.baseAddress!, rp = rb.baseAddress!, ip = ib.baseAddress!, zim = zib.baseAddress!
                        for _ in 0..<iterations {
                            vDSP_DFT_Execute(forward, zp, zeros, rp, ip)
                            vDSP_vmul(rp, 1, mask, 1, rp, 1, count)
                            vDSP_vmul(ip, 1, mask, 1, ip, 1, count)
                            vDSP_DFT_Execute(inverse, rp, ip, zp, zim)
                            // z = z·bad + good
                            vDSP_vma(zp, 1, badMask, 1, good, 1, zp, 1, count)
                        }
                    }
                }
            }
        }
        return z
        #else
        let original = block.map(Double.init)
        var re = original
        var im = [Double](repeating: 0, count: n)
        for _ in 0..<iterations {
            for i in 0..<n { im[i] = 0 }
            fft.forward(&re, &im)
            for k in 0..<n where !keep[k] { re[k] = 0; im[k] = 0 }
            fft.inverse(&re, &im)
            for i in 0..<n where !bad[i] { re[i] = original[i] }
        }
        return re.map(Float.init)
        #endif
    }
}
