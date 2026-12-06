// AF scopes: oscilloscope and AF spectrum of the receive audio.
//
// A port of the 1KO125 firmware's AF scopes (src/af_scope.c), so the Mac
// shows the audio the same way the radio does:
//
//   oscilloscope: 20 ms, triggered on a rising zero crossing (a steady
//                 trace for a tone or a voice), auto gain (fast attack,
//                 slow release, never below -34 dBFS so silence stays flat)
//   spectrum:     Hann window, power in dB averaged with "Spec. beta";
//                 horizontal axis from 0 Hz to 3 kHz, or to the top of the
//                 RX filter (next 500 Hz) when it is wider; vertical scale
//                 fitted to the passband: bottom just under the noise (its
//                 20th percentile, following slowly), top just over the
//                 strongest peak (up at once, down slowly), 20 dB at least.
//
// The caller renders `frameInterval` apart (the radio renders every 50 ms)
// so the scale moves at the same speed as on the radio.

/// The receive passband in audio Hz.
public struct AFPassband: Equatable, Sendable {
    public var low: Int
    public var high: Int

    public init(low: Int, high: Int) {
        self.low = low
        self.high = high
    }

    /// The filter edges as the radio reports or estimates them; without
    /// any, 0–3 kHz. CW and AM/NFM edges are already in audio Hz (AM/NFM
    /// demodulate to 0…high).
    public init(_ edges: FilterEdges?) {
        guard let edges, edges.high > edges.low else {
            self.init(low: 0, high: AFAnalyzer.minimumAxisTop)
            return
        }
        self.init(low: edges.low, high: edges.high)
    }
}

public final class AFAnalyzer {
    public static let minimumAxisTop = 3000      // AF_SCALE_MIN
    static let minimumRangeDB: Float = 20        // AF_DB_MIN

    public let sampleRate: Double
    public let fftSize: Int
    /// Samples in the oscilloscope window (20 ms).
    public let scopeSamples: Int
    /// "Spec. beta" of the radio (0…0.9): weight of the old average.
    public var beta: Float = 0.7

    private let fft: FFT
    private let window: [Float]
    private var smooth: [Float] = []
    private var scopePeak: Float = 0.05
    private var floorDB: Float = 0
    private var topDB: Float = 0
    private var floorReset = true

    public init(sampleRate: Double = 16_000, fftSize: Int = 2048, scopeMilliseconds: Double = 20) {
        self.sampleRate = sampleRate
        self.fftSize = fftSize
        scopeSamples = Int(sampleRate * scopeMilliseconds / 1000)
        fft = FFT(size: fftSize)
        window = (0..<fftSize).map { 0.5 - 0.5 * Float.cos(2 * Float.pi * Float($0) / Float(fftSize - 1)) }
    }

    public func reset() {
        smooth = []
        scopePeak = 0.05
        floorReset = true
    }

    /// Top of the horizontal axis for a passband.
    public func axisTop(for passband: AFPassband) -> Int {
        var top = (passband.high + 499) / 500 * 500
        top = max(top, Self.minimumAxisTop)
        return min(top, Int(sampleRate) / 2)
    }

    // MARK: Oscilloscope

    /// `audio`: the newest `fftSize` samples. Returns `width` points in
    /// -1…1 (fraction of the half height; 0.9 at the auto-gain peak).
    public func oscilloscope(_ audio: [Float], width: Int) -> [Float] {
        let n = audio.count, w = scopeSamples
        guard width > 1, n >= 4 * w else { return [Float](repeating: 0, count: max(width, 0)) }

        var pk: Float = 0
        for i in (n - 4 * w)..<n { pk = max(pk, abs(audio[i])) }
        scopePeak = pk > scopePeak ? pk : scopePeak * 0.9 + pk * 0.1
        if scopePeak < 0.02 { scopePeak = 0.02 }

        // The last rising zero crossing that leaves a whole window after it.
        let threshold = scopePeak * 0.1
        var start = n - w
        var i = n - w
        while i > n - 3 * w {
            if audio[i - 1] < 0, audio[i] >= 0, audio[i - 2] < -threshold { start = i; break }
            i -= 1
        }

        let gain = 0.9 / scopePeak
        var out = [Float](repeating: 0, count: width)
        for x in 0..<width {
            let pos = Float(start) + Float(x) * Float(w - 1) / Float(width - 1)
            let j = Int(pos)
            var s = audio[j]
            if j + 1 < n { s += (pos - Float(j)) * (audio[j + 1] - audio[j]) }
            out[x] = min(max(s * gain, -1), 1)
        }
        return out
    }

    // MARK: Spectrum

    /// `audio`: the newest `fftSize` samples. Returns `width` points in
    /// 0…1 covering 0 Hz … `axisTop(for: passband)`.
    public func spectrum(_ audio: [Float], passband: AFPassband, width: Int) -> [Float] {
        guard width > 1, audio.count == fftSize else { return [Float](repeating: 0, count: max(width, 0)) }
        let half = fftSize / 2

        var re = [Float](repeating: 0, count: fftSize)
        var im = [Float](repeating: 0, count: fftSize)
        for i in 0..<fftSize { re[i] = audio[i] * window[i] }
        fft.forward(&re, &im)

        var db = [Float](repeating: 0, count: half)
        for i in 0..<half {
            db[i] = 10 * Float.log10(re[i] * re[i] + im[i] * im[i] + 1e-12)
        }
        if smooth.count != half {
            smooth = db
        } else {
            let a = 1 - beta
            for i in 0..<half { smooth[i] += a * (db[i] - smooth[i]) }
        }

        let top = axisTop(for: passband)
        let hzPerBin = Float(sampleRate) / Float(fftSize)
        let lo = max(passband.low, 0)
        let hi = max(min(passband.high, Int(sampleRate) / 2), lo + 100)
        let b0 = min(Int(Float(lo) / hzPerBin), half - 1)
        let b1 = min(Int(Float(hi) / hzPerBin) + 1, half - 1)

        let sorted = smooth[b0...b1].sorted()
        let noise = sorted[sorted.count / 5], peak = sorted[sorted.count - 1]
        if floorReset {
            floorDB = noise
            topDB = peak
            floorReset = false
        } else {
            floorDB += 0.1 * (noise - floorDB)
            topDB = peak > topDB ? peak : topDB + 0.03 * (peak - topDB)
        }
        let loDB = floorDB - 3
        let hiDB = max(topDB + 3, loDB + Self.minimumRangeDB)

        var out = [Float](repeating: 0, count: width)
        for x in 0..<width {
            let hz = Float(x) * Float(top) / Float(width - 1)
            let bf = hz / hzPerBin
            let bi = min(max(Int(bf), 0), half - 2)
            let f = bf - Float(bi)
            let v = smooth[bi] + f * (smooth[bi + 1] - smooth[bi])
            out[x] = min(max((v - loDB) / (hiDB - loDB), 0), 1)
        }
        return out
    }
}

/// Labels of the AF spectrum axis, as on the radio: ticks every 500 Hz,
/// labels every 500 Hz ("0.5", "1k", "1.5"…) or every 1 kHz when the axis
/// is wider than 3 kHz.
public enum AFAxis {
    public static func ticks(top: Int) -> [Int] {
        stride(from: 500, through: top, by: 500).map { $0 }
    }

    public static func labels(top: Int) -> [(hz: Int, text: String)] {
        let step = top > AFAnalyzer.minimumAxisTop ? 1000 : 500
        return stride(from: step, through: top, by: step).map { f in
            (f, f % 1000 == 0 ? "\(f / 1000)k" : "\(f / 1000).5")
        }
    }
}

/// Iterative radix-2 complex FFT (in place). Small and dependency-free so
/// it runs on Linux for the tests; 2048 points at 20 frames/s is nothing.
/// High-resolution spectrum of a slice of the audio band, for the tuning
/// display of the digital modes (e.g. ±400 Hz around the RTTY tones).
/// 4096-point FFT at 16 kHz: 3.9 Hz per bin; Hann window; dB per column.
public final class ZoomSpectrum {
    public let sampleRate: Double
    public let fftSize: Int
    private let fft: FFT
    private let window: [Float]
    private var smoothed: [Float] = []

    public init(sampleRate: Double = 16_000, fftSize: Int = 4096) {
        self.sampleRate = sampleRate
        self.fftSize = fftSize
        fft = FFT(size: fftSize)
        window = (0..<fftSize).map { 0.5 - 0.5 * Float.cos(2 * Float.pi * Float($0) / Float(fftSize - 1)) }
    }

    public func reset() { smoothed = [] }

    /// dB (relative) for `columns` columns from `low` to `high` Hz of the
    /// newest `fftSize` samples, lightly averaged over calls.
    public func spectrum(_ audio: [Float], low: Double, high: Double, columns: Int) -> [Float] {
        guard columns > 0, high > low else { return [] }
        var re = [Float](repeating: 0, count: fftSize)
        var im = [Float](repeating: 0, count: fftSize)
        let n = min(audio.count, fftSize)
        let offset = fftSize - n
        for i in 0..<n { re[offset + i] = audio[audio.count - n + i] * window[offset + i] }
        fft.forward(&re, &im)
        let binHz = sampleRate / Double(fftSize)
        var out = [Float](repeating: -120, count: columns)
        for c in 0..<columns {
            let f0 = low + (high - low) * Double(c) / Double(columns)
            let f1 = low + (high - low) * Double(c + 1) / Double(columns)
            let b0 = max(1, Int(f0 / binHz)), b1 = min(fftSize / 2 - 1, max(b0, Int(f1 / binHz)))
            var p: Float = 0
            for b in b0...b1 { p = max(p, re[b] * re[b] + im[b] * im[b]) }
            out[c] = 10 * Float.log10(p + 1e-12)
        }
        if smoothed.count != columns { smoothed = out } else {
            for i in 0..<columns { smoothed[i] += (out[i] - smoothed[i]) * 0.5 }
        }
        return smoothed
    }
}

struct FFT {
    let size: Int
    private let cosTable: [Float]
    private let sinTable: [Float]
    private let bitReverse: [Int]

    init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0, "FFT size must be a power of 2")
        self.size = size
        cosTable = (0..<size / 2).map { Float.cos(2 * Float.pi * Float($0) / Float(size)) }
        sinTable = (0..<size / 2).map { -Float.sin(2 * Float.pi * Float($0) / Float(size)) }
        var bits = 0
        while 1 << bits < size { bits += 1 }
        bitReverse = (0..<size).map { i in
            var r = 0, v = i
            for _ in 0..<bits { r = (r << 1) | (v & 1); v >>= 1 }
            return r
        }
    }

    func forward(_ re: inout [Float], _ im: inout [Float]) {
        for i in 0..<size {
            let j = bitReverse[i]
            if j > i { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= size {
            let halfLen = len / 2, step = size / len
            var start = 0
            while start < size {
                for k in 0..<halfLen {
                    let wr = cosTable[k * step], wi = sinTable[k * step]
                    let a = start + k, b = a + halfLen
                    let tr = re[b] * wr - im[b] * wi
                    let ti = re[b] * wi + im[b] * wr
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                }
                start += len
            }
            len <<= 1
        }
    }
}

private extension Float {
    static func cos(_ x: Float) -> Float { Float(_cos(Double(x))) }
    static func sin(_ x: Float) -> Float { Float(_sin(Double(x))) }
    static func log10(_ x: Float) -> Float { Float(_log10(Double(x))) }
}

#if canImport(Darwin)
import Darwin
private func _cos(_ x: Double) -> Double { Darwin.cos(x) }
private func _sin(_ x: Double) -> Double { Darwin.sin(x) }
private func _log10(_ x: Double) -> Double { Darwin.log10(x) }
#elseif canImport(Glibc)
import Glibc
private func _cos(_ x: Double) -> Double { Glibc.cos(x) }
private func _sin(_ x: Double) -> Double { Glibc.sin(x) }
private func _log10(_ x: Double) -> Double { Glibc.log10(x) }
#endif
