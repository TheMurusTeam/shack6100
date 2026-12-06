import Foundation
import Synchronization
import RNNoiseLib
import X6100Kit

/// Noise reduction of what is heard, on the iPad: RNNoise (Xiph.Org,
/// BSD), a recurrent network that keeps speech and lowers the rest. The
/// Mac uses WDSP's NNR (GPL), which the App Store build cannot carry.
///
/// RNNoise works at 48 kHz in frames of 480 samples (10 ms): the 16 kHz
/// audio is resampled up, denoised, and resampled down. Its output is two
/// frames late (the analysis window, then one frame of look-ahead).
///
/// Level: RNNoise is trained on speech at ordinary levels and leaves quiet
/// frames alone (it calls them silence), so the radio's audio is brought to
/// a steady level before it (slow automatic gain, up to +30 dB) and put
/// back after it, with the gain of the frame that comes out.
///
/// `reductionDB` caps how much the noise is lowered: the output is the
/// denoised signal plus what RNNoise took away, lowered by `reductionDB`
/// (the original delayed by the same two frames, so they line up).
///
/// The model is read once from `modelURL` (rnnoise_weights.bin, set by the
/// app); without it the audio passes through unchanged.
/// `process` and `reset` must be called from one queue (the audio receive
/// queue); `reductionDB` can be set from any thread.
public final class RNNoiseReducer: NoiseReducer, @unchecked Sendable {
    public static let reductionRange: ClosedRange<Double> = 0...50
    /// Where the weights are (the app sets it, from its bundle).
    nonisolated(unsafe) public static var modelURL: URL?

    /// The weights stay in memory for as long as the app runs: the model
    /// points into them.
    nonisolated(unsafe) private static let model: (data: Data, model: OpaquePointer)? = {
        guard let url = modelURL, let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        // The bytes must not move: a buffer of our own, never freed.
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: data.count, alignment: 64)
        data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
        guard let m = rnnoise_model_from_buffer(buffer, Int32(data.count)) else { return nil }
        return (data, m)
    }()

    /// False if the model could not be loaded: audio passes through.
    public var isReady: Bool { state != nil }

    public var reductionDB: Double {
        get { requested.withLock { $0 } }
        set {
            let v = min(max(newValue, Self.reductionRange.lowerBound), Self.reductionRange.upperBound)
            requested.withLock { $0 = v }
        }
    }
    private let requested: Mutex<Double>

    private let frame = Int(rnnoise_get_frame_size())      // 480 at 48 kHz
    private let state: OpaquePointer?
    private var up = Resampler(from: 16_000, to: 48_000)
    private var down = Resampler(from: 48_000, to: 16_000)
    /// 48 kHz samples waiting for a whole frame, in 16-bit scale.
    private var pending: [Float] = []
    /// The last two input frames (as they came, before the gain): the dry
    /// signal lined up with RNNoise's output, oldest first.
    private var dry: [[Float]]
    /// The gains of the last two frames, oldest first.
    private var gains: [Float] = [1, 1]
    /// Level follower (16-bit scale RMS): up at once, down slowly.
    private var level: Float = 0
    private var inBuf: [Float]
    private var outBuf: [Float]

    /// The level RNNoise gets (16-bit scale RMS, about −20 dBFS).
    private static let targetLevel: Float = 3300
    /// Most and least gain before RNNoise.
    private static let maxGain: Float = 31.6        // +30 dB
    private static let minGain: Float = 0.25        // −12 dB
    /// Per frame (10 ms): the level falls by this factor (about 3 s to −20 dB).
    private static let levelRelease: Float = 0.9923

    public init(reductionDB: Double = 40) {
        requested = Mutex(min(max(reductionDB, Self.reductionRange.lowerBound), Self.reductionRange.upperBound))
        state = Self.model.flatMap { rnnoise_create($0.model) }
        let zeros = [Float](repeating: 0, count: frame)
        dry = [zeros, zeros]
        inBuf = zeros
        outBuf = zeros
    }

    deinit {
        if let state { rnnoise_destroy(state) }
    }

    public func reset() {
        up.reset()
        down.reset()
        pending = []
        let zeros = [Float](repeating: 0, count: frame)
        dry = [zeros, zeros]
        gains = [1, 1]
        level = 0
    }

    public func process(_ samples: [Int16]) -> [Int16] {
        guard let state else { return samples }
        // Up to 48 kHz, in RNNoise's 16-bit scale.
        pending.append(contentsOf: up.process(samples).map { $0 * 32768 })
        let keep = Float(pow(10, -reductionDB / 20))
        var out48: [Float] = []
        out48.reserveCapacity(pending.count)
        var used = 0
        while pending.count - used >= frame {
            let input = Array(pending[used..<(used + frame)])
            // The frame's level, and the gain that brings it to the target.
            var sum: Float = 0
            for v in input { sum += v * v }
            let rms = (sum / Float(frame)).squareRoot()
            level = max(rms, level * Self.levelRelease)
            let gain = level > 0 ? min(max(Self.targetLevel / level, Self.minGain), Self.maxGain) : Self.maxGain
            for i in 0..<frame { inBuf[i] = input[i] * gain }
            _ = rnnoise_process_frame(state, &outBuf, inBuf)
            // What comes out is two frames old: its gain off, and the dry
            // signal of the same frame.
            let back = 1 / gains[0], old = dry[0]
            for i in 0..<frame {
                let denoised = outBuf[i] * back
                // Denoised + what was taken away, lowered: the noise goes
                // down by `reductionDB` at most.
                out48.append(denoised + keep * (old[i] - denoised))
            }
            dry = [dry[1], input]
            gains = [gains[1], gain]
            used += frame
        }
        if used > 0 { pending.removeFirst(used) }
        let out16 = down.process(out48.map { $0 / 32768 })
        return out16.map { Int16(max(-32768, min(32767, ($0 * 32768).rounded()))) }
    }
}
