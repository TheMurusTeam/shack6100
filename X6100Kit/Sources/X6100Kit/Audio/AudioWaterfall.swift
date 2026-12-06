#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Synchronization

/// Waterfall rows computed from the receive audio, for the modes that work
/// at a fixed dial frequency (FT8/FT4/FT2): the horizontal axis is audio
/// Hz. As the firmware's app waterfall (app_wf.c):
///
/// - 15 rows a second, each an FFT over the newest samples, with at least
///   one bin per column (a power of two, up to 8192: 2 Hz bins);
/// - each column is the strongest bin under it, so a narrow signal does
///   not flicker;
/// - levels are dB above the noise floor (the 20th percentile of the row,
///   smoothed over about 2 s), 0…30 dB mapped to 0…1;
/// - "calm": each row is 65% new, 35% the rows before.
///
/// `process` runs on the audio queue; `columns` can be set from any thread.
public final class AudioWaterfall: @unchecked Sendable {
    public struct Row: Sendable {
        /// 0…1 per column, from `low` to `high` Hz.
        public let values: [Float]
        /// When the audio of this row was received (seconds since 1970):
        /// the middle of its FFT window.
        public let time: Double
    }

    public static let rowsPerSecond = 15
    public static let rangeDB: Float = 30
    private static let calmNew: Float = 0.65

    public let sampleRate: Int
    public let low: Int
    public let high: Int

    /// Columns per row (the view's width in points).
    public var columns: Int {
        get { requestedColumns.withLock { $0 } }
        set { requestedColumns.withLock { $0 = max(newValue, 2) } }
    }
    private let requestedColumns: Mutex<Int>

    private var activeColumns = 0
    private var fftSize = 0
    private var fft: RadixFFT?
    private var window: [Double] = []
    private var history: [Double] = []      // ring of the newest fftSize samples
    private var historyAt = 0               // where the next sample goes (= the oldest)
    private var historyFill = 0
    private var sinceRow = 0.0
    private var floorDB: Float?
    private var calm: [Float] = []

    public init(sampleRate: Int = 16_000, low: Int, high: Int, columns: Int = 800) {
        self.sampleRate = sampleRate
        self.low = low
        self.high = high
        requestedColumns = Mutex(max(columns, 2))
    }

    /// FFT points for a width: at least one bin per column.
    static func fftSize(columns: Int, sampleRate: Int, span: Int) -> Int {
        let want = columns * sampleRate / max(span, 1)
        var n = 1024
        while n < want && n < 8192 { n *= 2 }
        return n
    }

    public func reset() {
        activeColumns = 0
        floorDB = nil
        calm = []
        sinceRow = 0
        historyFill = 0
        historyAt = 0
        for i in history.indices { history[i] = 0 }
    }

    /// Adds received audio; returns the rows it completed. `endTime`: when
    /// the last of `samples` was received (seconds since 1970).
    public func process(_ samples: [Int16], endTime: Double) -> [Row] {
        configureIfNeeded()
        let rowSamples = Double(sampleRate) / Double(Self.rowsPerSecond)
        var rows: [Row] = []
        let n = fftSize
        for (i, s) in samples.enumerated() {
            history[historyAt] = Double(s) / 32768
            historyAt += 1
            if historyAt == n { historyAt = 0 }
            if historyFill < n { historyFill += 1 }
            sinceRow += 1
            if sinceRow >= rowSamples {
                sinceRow -= rowSamples
                guard historyFill >= n / 2 else { continue }
                let behind = Double(samples.count - 1 - i) / Double(sampleRate)
                let centre = Double(n) / 2 / Double(sampleRate)
                rows.append(Row(values: makeRow(), time: endTime - behind - centre))
            }
        }
        return rows
    }

    private func configureIfNeeded() {
        let c = columns
        guard c != activeColumns else { return }
        activeColumns = c
        let n = Self.fftSize(columns: c, sampleRate: sampleRate, span: high - low)
        if n != fftSize {
            fftSize = n
            fft = RadixFFT(size: n)
            window = (0..<n).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n)) }
            history = [Double](repeating: 0, count: n)
            historyAt = 0
            historyFill = 0
        }
        calm = []
        floorDB = nil
    }

    private func makeRow() -> [Float] {
        guard let fft else { return [] }
        let n = fftSize
        var re = [Double](repeating: 0, count: n)
        var im = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var j = historyAt + i
            if j >= n { j -= n }
            re[i] = history[j] * window[i]
        }
        fft.forward(&re, &im)

        let c = activeColumns
        let binHz = Double(sampleRate) / Double(n)
        let lo = Double(low) / binHz, hi = Double(high) / binHz
        let bins = hi - lo
        var row = [Float](repeating: -200, count: c)
        for x in 0..<c {
            let b0 = Int(lo + Double(x) * bins / Double(c))
            var b1 = Int(lo + Double(x + 1) * bins / Double(c))
            if b1 <= b0 { b1 = b0 + 1 }
            var best = 0.0
            for b in b0..<min(b1, n / 2) { best = max(best, re[b] * re[b] + im[b] * im[b]) }
            row[x] = Float(10 * log10(best + 1e-20))
        }

        // Noise floor: the 20th percentile, smoothed over ~2 s.
        let now = row.sorted()[c / 5]
        let floor = floorDB.map { $0 + 0.05 * (now - $0) } ?? now
        floorDB = floor

        if calm.count != c { calm = row.map { $0 - floor } }
        for x in 0..<c { calm[x] += Self.calmNew * ((row[x] - floor) - calm[x]) }
        return calm.map { min(max($0 / Self.rangeDB, 0), 1) }
    }
}
