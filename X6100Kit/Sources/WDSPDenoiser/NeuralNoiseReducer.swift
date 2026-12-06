#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Synchronization
import WDSPNNR
import X6100Kit

/// Noise reduction of what is heard, on the Mac: WDSP's neural network NR
/// (Warren Pratt, NR0V), trained on real HF noise and speech sent through
/// an SSB channel. The generic speech denoisers mute weak SSB; this one
/// does not.
///
/// - Short-time spectrum: 512-point FFT (32 ms at 16 kHz), hop 256,
///   square-root Hann window on both sides, as in WDSP's nnr.c.
/// - The network gives a gain for each bin; the gain never goes below
///   `reductionDB` under 0 dB.
///
/// Delay: 32 ms (one frame plus one frame of look-ahead).
/// `process` and `reset` must be called from one queue (the audio receive
/// queue); `reductionDB` can be set from any thread.
public final class NeuralNoiseReducer: NoiseReducer, @unchecked Sendable {
    public static let fftSize = 512
    public static let hop = 256
    public static let sampleRate = 16_000
    public static let reductionRange: ClosedRange<Double> = 0...50

    /// Delay of the output, in samples.
    public let delay: Int

    /// Most the noise is lowered, in dB (0…50).
    public var reductionDB: Double {
        get { requestedReduction.withLock { $0 } }
        set {
            let v = min(max(newValue, Self.reductionRange.lowerBound), Self.reductionRange.upperBound)
            requestedReduction.withLock { $0 = v }
        }
    }
    private let requestedReduction: Mutex<Double>
    private var appliedReduction = -1.0

    /// False if the built-in model could not be loaded: audio passes
    /// through unchanged.
    public var isReady: Bool { net != nil }

    private let net: NNET?
    private let n = NeuralNoiseReducer.fftSize
    private let bins = NeuralNoiseReducer.fftSize / 2 + 1
    private let window: [Double]
    private let fft = RadixFFT(size: NeuralNoiseReducer.fftSize)

    private var input: [Double]
    private var output: [Double]
    private var pending: [Double] = []
    private var xre: [Double], xim: [Double], yre: [Double], yim: [Double]

    public init(reductionDB: Double = 40) {
        requestedReduction = Mutex(min(max(reductionDB, Self.reductionRange.lowerBound), Self.reductionRange.upperBound))
        window = (0..<Self.fftSize).map {
            (0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Self.fftSize))).squareRoot()
        }
        input = [Double](repeating: 0, count: Self.fftSize)
        output = [Double](repeating: 0, count: Self.fftSize)
        xre = [Double](repeating: 0, count: Self.fftSize / 2 + 1)
        xim = xre; yre = xre; yim = xre

        var nbins: Int32 = 0, rate: Int32 = 0, nfft: Int32 = 0, hop: Int32 = 0, lookahead: Int32 = 0
        var bandLow = 0.0, bandHigh = 0.0
        var made: NNET?
        if nnet_probe_slot(0, &nbins, &rate, &nfft, &hop, &lookahead, &bandLow, &bandHigh) != 0,
           Int(rate) == Self.sampleRate, Int(nfft) == Self.fftSize, Int(hop) == Self.hop,
           let m = create_nnet_slot(0, Int32(Self.fftSize / 2 + 1), lookahead, -reductionDB,
                                    Double(Self.sampleRate) / Double(Self.hop), bandLow, bandHigh) {
            if ok_nnet(m) != 0 { made = m } else { destroy_nnet(m) }
        }
        net = made
        delay = made == nil ? Self.fftSize : Self.fftSize - Self.hop + Int(lookahead) * Self.hop
    }

    deinit {
        if let net { destroy_nnet(net) }
    }

    public func reset() {
        for i in 0..<n { input[i] = 0; output[i] = 0 }
        pending = []
        if let net { flush_nnet(net) }
    }

    /// Filters `samples`; returns as many samples as it got (32 ms late).
    public func process(_ samples: [Int16]) -> [Int16] {
        for s in samples { pending.append(Double(s) / 32768) }
        var out: [Int16] = []
        out.reserveCapacity(samples.count)
        var used = 0
        while pending.count - used >= Self.hop {
            let block = processHop(pending[used..<(used + Self.hop)])
            used += Self.hop
            for v in block { out.append(Int16(max(-32768, min(32767, (v * 32768).rounded())))) }
        }
        if used > 0 { pending.removeFirst(used) }
        return out
    }

    /// Float version, for the tests and offline tools.
    public func process(_ samples: [Float]) -> [Float] {
        process(samples.map { Int16(max(-32768, min(32767, ($0 * 32768).rounded()))) }).map { Float($0) / 32768 }
    }

    private func processHop(_ hop: ArraySlice<Double>) -> [Double] {
        let h = Self.hop
        input.removeFirst(h)
        input.append(contentsOf: hop)
        guard let net else {
            // No model: the input, as late as the model would make it.
            output.append(contentsOf: hop)
            let block = Array(output[0..<h])
            output.removeFirst(h)
            return block
        }
        let reduction = reductionDB
        if reduction != appliedReduction {
            setFloor_nnet(net, -reduction)
            appliedReduction = reduction
        }

        var re = [Double](repeating: 0, count: n)
        var im = [Double](repeating: 0, count: n)
        for i in 0..<n { re[i] = input[i] * window[i] }
        fft.forward(&re, &im)
        for k in 0..<bins { xre[k] = re[k]; xim[k] = im[k] }
        run_nnet(net, xre, xim, &yre, &yim)

        // Back to time: a real signal's spectrum, DC and Nyquist real.
        for k in 0..<bins { re[k] = yre[k]; im[k] = yim[k] }
        im[0] = 0
        im[n / 2] = 0
        for k in 1..<(n / 2) { re[n - k] = re[k]; im[n - k] = -im[k] }
        fft.inverse(&re, &im)
        // Overlap-add: the square-root Hann pair adds up to 1 at 50% overlap.
        for i in 0..<n { output[i] += re[i] * window[i] }
        let block = Array(output[0..<h])
        output.removeFirst(h)
        output.append(contentsOf: [Double](repeating: 0, count: h))
        return block
    }
}
