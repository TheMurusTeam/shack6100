import Foundation

/// "Scan AM Broadcast": the 1KO125 firmware's broadcast scan
/// (app_broadcast.c) on the scope frames the radio sends.
///
/// Each press goes to the next station up. The scan looks at the spectrum,
/// not one channel at a time: the dial is moved so that the middle 80 % of
/// the span covers the next channels; after the wait a few frames are
/// averaged and each channel in it is checked: a station is a peak at the
/// channel (± 2 bins) `level` dB over the noise of the span (its median),
/// 3 dB over the spectrum 1.2–2.5 kHz around it (a carrier, not a strong
/// neighbour's sideband), with its modulation: the power 0.3–3.5 kHz below
/// and above, the weaker side, `audio` dB over the noise (a carrier alone,
/// or a neighbour's sideband on one side, is left out). The stations of a
/// span are kept: the next press goes to the next of them at once, and
/// measures the next span after the last one (the list is forgotten when
/// the dial moves, after 2 minutes). At the end of the band the scan goes
/// on with the next band from its first channel; after a whole round of
/// bands with no station it stops.
///
/// The band is the one the dial is in; outside the bands, the next one up.
/// Driven from the main thread: `next` (the button), `frame` (every scope
/// frame), `tick` (about 20 times a second).
public final class BroadcastScan {
    public struct Band: Sendable {
        public let name: String
        public let low: Int, high: Int, step: Int
    }

    /// The broadcast bands of the band plan the scope shows (BandPlan,
    /// "xxm BC"; the firmware's table goes a little wider on 75, 49, 41 and
    /// 31 m, into other services).
    public static let bands: [Band] = [
        Band(name: "LW", low: 153_000, high: 279_000, step: 9000),
        Band(name: "MW", low: 531_000, high: 1_602_000, step: 9000),
        Band(name: "120 m", low: 2_300_000, high: 2_495_000, step: 5000),
        Band(name: "90 m", low: 3_200_000, high: 3_400_000, step: 5000),
        Band(name: "75 m", low: 3_950_000, high: 4_000_000, step: 5000),
        Band(name: "60 m", low: 4_750_000, high: 5_060_000, step: 5000),
        Band(name: "49 m", low: 5_900_000, high: 6_200_000, step: 5000),
        Band(name: "41 m", low: 7_200_000, high: 7_450_000, step: 5000),
        Band(name: "31 m", low: 9_400_000, high: 9_900_000, step: 5000),
        Band(name: "25 m", low: 11_600_000, high: 12_100_000, step: 5000),
        Band(name: "22 m", low: 13_570_000, high: 13_870_000, step: 5000),
        Band(name: "19 m", low: 15_100_000, high: 15_800_000, step: 5000),
        Band(name: "16 m", low: 17_480_000, high: 17_900_000, step: 5000),
        Band(name: "15 m", low: 18_900_000, high: 19_020_000, step: 5000),
        Band(name: "13 m", low: 21_450_000, high: 21_850_000, step: 5000),
        Band(name: "11 m", low: 25_670_000, high: 26_100_000, step: 5000),
    ]

    /// Which channels are looked at: every channel of the band, those of the
    /// schedule, those the schedule says are on the air now.
    public enum Channels: Int, Sendable { case all, schedule, onAir }

    public enum State: Sendable { case idle, settle, collect }

    // Settings (the radio's defaults)
    public var channels = Channels.all
    public var wait = 0.7
    public var level = 10.0
    public var audio = 4.0
    /// dB per step of the scope's 0…200 values: the firmware maps its
    /// display range to 0…200, 48 dB with automatic levels.
    public var dBPerUnit = 48.0 / 200

    static let frames = 4, use = 0.8, peakBins = 2
    static let sideLow = 1200.0, sideHigh = 2500.0, sideDB = 3.0
    static let modLow = 300.0, modHigh = 3500.0
    static let frameTimeout = 3.0, listLife = 120.0

    public private(set) var state = State.idle
    public var isRunning: Bool { state != .idle }
    public private(set) var band: Int?

    /// Tune: AM on this frequency.
    public var tune: ((Int) -> Void)?
    public var message: ((String) -> Void)?
    public var stateChanged: (() -> Void)?
    /// The schedule's frequencies (for `.schedule` and `.onAir`).
    public var scheduleFrequencies: ((Int, Int, Bool) -> [Int])?
    /// What to say about a station found (its name).
    public var describe: ((Int) -> String)?

    private var since = 0.0
    private var dial = 0
    private var ch: [Int] = []
    private var nextIndex = 0
    private var fromBandStart = false
    private var loOffset = 0
    private var misses = 0
    private var acc: [Double] = []
    private var accLower = 0, accUpper = 0, accCount = 0
    private var list: [Int] = []
    private var listPos = -1
    private var listTime = 0.0
    private var listDial = 0
    private var hops = 0

    public init() {}

    // MARK: Input

    /// The button: the next station up; during a measure, stop.
    public func next(now: Double, dial current: Int) {
        if isRunning {
            stop("Scan stopped")
            return
        }
        hops = 0
        let onList = !list.isEmpty && listPos >= 0 && current == listDial
        let fresh = onList && now - listTime < Self.listLife
        if fresh && listPos + 1 < list.count {
            goStation(listPos + 1)
            return
        }
        if fresh && nextIndex >= 0 && nextIndex < ch.count {
            list = []
            listPos = -1
            misses = 0
            move(now: now)
            return
        }
        if fresh {
            endOfBand(now: now)
            return
        }
        // A new scan from the dial, in its band (or the next band up).
        if let b = Self.bands.firstIndex(where: { current >= $0.low - $0.step / 2 && current <= $0.high + $0.step / 2 }) {
            band = b
            fromBandStart = false
        } else {
            band = Self.bands.firstIndex { $0.low > current } ?? 0
            fromBandStart = true
        }
        start(now: now, dial: current)
    }

    public func stop(_ why: String?) {
        guard state != .idle else { return }
        state = .idle
        accCount = 0
        stateChanged?()
        if let why { message?(why) }
    }

    /// Every scope frame (RX).
    public func frame(_ f: ScopeFrame) {
        if f.span > 0 && !f.outOfRange { lastSpan = f.span }
        guard state == .collect, !f.values.isEmpty, !f.outOfRange else { return }
        if accCount > 0 && (f.lowerEdge != accLower || f.upperEdge != accUpper || f.values.count != acc.count) {
            accCount = 0                      // moved: start again
        }
        if accCount == 0 {
            acc = Array(repeating: 0, count: f.values.count)
            accLower = f.lowerEdge
            accUpper = f.upperEdge
        }
        for (i, v) in f.values.enumerated() { acc[i] += Double(v) * dBPerUnit }
        accCount += 1
    }

    public func tick(now: Double, dial current: Int) {
        guard state != .idle else { return }
        if current != dial {
            list = []
            listPos = -1
            stop("Scan stopped: frequency changed")
            return
        }
        let t = now - since
        switch state {
        case .settle:
            if t >= wait {
                accCount = 0
                state = .collect
                since = now
            }
        case .collect:
            if accCount >= Self.frames {
                checkSpan(now: now)
            } else if t >= Self.frameTimeout {
                stop("Scan stopped: no spectrum from the radio")
            }
        case .idle:
            break
        }
    }

    // MARK: Scan

    private func buildChannels(_ b: Band) {
        switch channels {
        case .all: ch = Array(stride(from: b.low, through: b.high, by: b.step))
        case .schedule: ch = scheduleFrequencies?(b.low, b.high, false) ?? []
        case .onAir: ch = scheduleFrequencies?(b.low, b.high, true) ?? []
        }
    }

    private func start(now: Double, dial current: Int) {
        guard let b = band else { return }
        list = []
        listPos = -1
        buildChannels(Self.bands[b])
        guard !ch.isEmpty else { return endOfBand(now: now) }
        nextIndex = 0
        if !fromBandStart {
            while nextIndex < ch.count && ch[nextIndex] <= current + 500 { nextIndex += 1 }
        }
        fromBandStart = false
        misses = 0
        guard nextIndex < ch.count else { return endOfBand(now: now) }
        message?("Scan \(Self.bands[b].name) up")
        move(now: now)
    }

    /// The dial for the span that starts with channel `nextIndex`.
    private func move(now: Double) {
        guard let b = band else { return }
        var half = Int(Double(lastSpan) * Self.use / 2) - Self.bands[b].step / 2
        if half < 0 { half = 0 }
        tuneTo(ch[nextIndex] + half - loOffset)
        state = .settle
        since = now
        stateChanged?()
    }

    /// The span of the last frames seen (the scope's zoom).
    private var lastSpan = 100_000

    private func tuneTo(_ hz: Int) {
        dial = hz
        tune?(hz)
    }

    private func goStation(_ i: Int) {
        stop(nil)
        listPos = i
        tuneTo(list[i])
        listDial = dial
        let k = String(format: "%.0f kHz", Double(list[i]) / 1000)
        let d = describe?(list[i]) ?? ""
        message?(d.isEmpty ? k : "\(k)  \(d)")
    }

    private func endOfBand(now: Double) {
        stop(nil)
        list = []
        listPos = -1
        hops += 1
        if hops > Self.bands.count {
            hops = 0
            message?("Scan stopped: no station in any band")
            return
        }
        band = ((band ?? -1) + 1) % Self.bands.count
        let b = Self.bands[band!]
        tuneTo(b.low)
        fromBandStart = true
        start(now: now, dial: b.low)
    }

    private func checkSpan(now: Double) {
        let n = acc.count
        let a = acc.map { $0 / Double(accCount) }
        let lower = accLower, upper = accUpper
        accCount = 0
        lastSpan = upper - lower
        let base = (lower + upper) / 2
        loOffset = base - dial
        let binHz = Double(upper - lower) / Double(n)
        func bin(_ hz: Int) -> Int { Int(floor(Double(hz - lower) / binHz)) }
        func inSpan(_ hz: Int) -> Bool { abs(Double(hz - base)) <= Double(upper - lower) * Self.use / 2 }
        func maxOf(_ from: Int, _ to: Int) -> Double {
            let f = max(from, 0), t = min(to, n - 1)
            guard f <= t else { return -1e9 }
            return a[f...t].max() ?? -1e9
        }
        func meanDB(_ from: Int, _ to: Int) -> Double {
            let f = max(from, 0), t = min(to, n - 1)
            guard f <= t else { return -1e9 }
            let sum = a[f...t].reduce(0) { $0 + pow(10, $1 / 10) }
            return 10 * log10(sum / Double(t - f + 1) + 1e-30)
        }
        // The noise: the median of the part looked at.
        let lo = max(bin(base - Int(Double(upper - lower) * Self.use / 2)), 0)
        let hi = min(bin(base + Int(Double(upper - lower) * Self.use / 2)), n - 1)
        let part = lo <= hi ? a[lo...hi].sorted() : []
        let noise = part.isEmpty ? 0 : part[part.count / 2]

        let s1 = Int(Self.sideLow / binHz), s2 = Int(Self.sideHigh / binHz)
        var m1 = Int(Self.modLow / binHz)
        let m2 = Int(Self.modHigh / binHz)
        if m1 <= Self.peakBins { m1 = Self.peakBins + 1 }

        var checked = 0
        list = []
        listPos = -1
        while nextIndex >= 0 && nextIndex < ch.count && inSpan(ch[nextIndex]) {
            let hz = ch[nextIndex]
            nextIndex += 1
            checked += 1
            let c = bin(hz)
            let peak = maxOf(c - Self.peakBins, c + Self.peakBins)
            let side = max(maxOf(c - s2, c - s1), maxOf(c + s1, c + s2))
            let mod = min(meanDB(c - m2, c - m1), meanDB(c + m1, c + m2)) - noise
            if peak - noise >= level && peak - side >= Self.sideDB && mod >= audio {
                list.append(hz)
            }
        }
        if !list.isEmpty {
            hops = 0
            listTime = now
            goStation(0)
            return
        }
        if checked > 0 {
            misses = 0
        } else {
            misses += 1
            if misses >= 2 {            // never stay on one channel
                nextIndex += 1
                misses = 0
            }
        }
        if nextIndex >= ch.count { return endOfBand(now: now) }
        move(now: now)
    }
}
