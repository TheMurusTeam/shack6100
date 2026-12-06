import Dispatch
import Synchronization

/// The messages of one slot.
public struct FTxSlotResult: Sendable {
    /// Start of the slot (seconds since 1970, UTC).
    public let slotStart: Double
    public let ftxProtocol: FTxProtocol
    public let decodes: [FTxDecode]
}

/// When each received sample was on the air. Packets arrive with jitter,
/// so the time of sample n is t0 + n / rate, with t0 the earliest
/// arrival seen (the packets that waited least), allowed to creep up so
/// that a small difference between the radio's and the Mac's clocks is
/// followed. A jump of more than a second (a gap in the stream) starts
/// again.
struct SampleClock {
    let rate: Double
    private(set) var samples = 0
    private var t0: Double?

    init(rate: Int) { self.rate = Double(rate) }

    /// Time (s since 1970) of the sample after the last one added.
    var endTime: Double { (t0 ?? 0) + Double(samples) / rate }

    /// `count` samples arrived at `arrival`; returns the time of the end
    /// of them.
    mutating func add(_ count: Int, arrival: Double) -> Double {
        samples += count
        let estimate = arrival - Double(samples) / rate
        if let t = t0, estimate < t + 1, estimate > t - 1 {
            // 200 ppm of creep: more than any clock difference, less than
            // the jitter it must ignore.
            t0 = min(estimate, t + Double(count) / rate * 2e-4)
        } else {
            t0 = estimate
        }
        return endTime
    }

    mutating func reset() {
        samples = 0
        t0 = nil
    }

    /// Absolute index of the sample on the air at `time`.
    func index(at time: Double) -> Int {
        Int(((time - (t0 ?? 0)) * rate).rounded())
    }
}

/// Receives FT8/FT4/FT2: keeps the newest audio, timed by `SampleClock`,
/// and decodes each slot on a queue of its own once its signals are over.
///
/// `process` runs on the audio queue; the results come on the decode
/// queue (`onSlot`).
public final class FTxReceiver: @unchecked Sendable {
    public let sampleRate: Int
    private let onSlot: @Sendable (FTxSlotResult) -> Void
    private let decodeQueue = DispatchQueue(label: "x6100.ftx.decode", qos: .userInitiated)

    private struct Settings {
        var ftxProtocol: FTxProtocol = .ft8
        var ownCall = ""
        var latency = 0.0
        var paused = false
        var generation = 0
        /// Slots not to decode (ours: we were transmitting), in ms.
        var skipped: Set<Int64> = []
    }
    private let settings = Mutex(Settings())

    // Audio queue only.
    private var clock: SampleClock
    private var buffer: [Float] = []
    private var bufferStart = 0          // absolute index of buffer[0]
    private var decodedSlot: Double?
    private var activeGeneration = 0

    public init(sampleRate: Int = 16_000, onSlot: @escaping @Sendable (FTxSlotResult) -> Void) {
        self.sampleRate = sampleRate
        self.onSlot = onSlot
        clock = SampleClock(rate: sampleRate)
    }

    public var ftxProtocol: FTxProtocol {
        get { settings.withLock { $0.ftxProtocol } }
        set { settings.withLock { $0.ftxProtocol = newValue; $0.generation += 1 } }
    }

    /// The station's call, for messages to it with a hashed call.
    public var ownCall: String {
        get { settings.withLock { $0.ownCall } }
        set { settings.withLock { $0.ownCall = newValue } }
    }

    /// Delay from the air to the radio's audio stream (s), subtracted from
    /// the arrival times.
    public var latency: Double {
        get { settings.withLock { $0.latency } }
        set { settings.withLock { $0.latency = newValue } }
    }

    /// While transmitting: the received audio is not decoded (the slot is
    /// ours) but the clock keeps running.
    public var isPaused: Bool {
        get { settings.withLock { $0.paused } }
        set { settings.withLock { $0.paused = newValue } }
    }

    /// Don't decode the slot starting at `slotStart`: we transmit in it.
    public func skip(slotStart: Double) {
        _ = settings.withLock { $0.skipped.insert(Self.key(slotStart)) }
    }

    private static func key(_ t: Double) -> Int64 { Int64((t * 1000).rounded()) }

    /// When the decode of a slot starts: the end of the signals (0.5 s
    /// in, plus the transmission) and a margin for late ones (FT4: 1.2 s,
    /// its short symbols leave ft8_lib less room for a late start).
    public static func decodeTime(_ p: FTxProtocol) -> Double {
        min(p.slotSeconds, FTxCodec.startOffset + FTxCodec.signalSeconds(p) + (p == .ft4 ? 1.2 : 0.8))
    }

    /// Audio before the slot given to the decoder too: ft8_lib looks for a
    /// signal starting at most 10 symbols before its buffer, 1.6 s in FT8
    /// but only 0.48 s in FT4 (0.24 s in FT2), so an early signal (the
    /// radio's or the Mac's clock, the stream's timing) was never found.
    static let preRoll = 1.0

    /// Adds received audio; returns the time (s since 1970) the last sample
    /// was on the air, for the waterfall.
    @discardableResult
    public func process(_ samples: [Int16], arrival: Double) -> Double {
        let s = settings.withLock { $0 }
        if s.generation != activeGeneration {
            // Another protocol: its slots start again.
            activeGeneration = s.generation
            decodedSlot = nil
        }
        let end = clock.add(samples.count, arrival: arrival - s.latency)
        if buffer.isEmpty { bufferStart = clock.samples - samples.count }
        for v in samples { buffer.append(Float(v) / 32768) }

        // Keep the last slot and a little more.
        let keep = Int((s.ftxProtocol.slotSeconds + 2) * Double(sampleRate))
        if buffer.count > keep + sampleRate {
            let drop = buffer.count - keep
            buffer.removeFirst(drop)
            bufferStart += drop
        }

        // The slot whose signals are over: decode it once.
        let p = s.ftxProtocol
        let slotStart = p.slotStart(at: end - Self.decodeTime(p))
        guard decodedSlot != slotStart else { return end }
        let firstTime = decodedSlot == nil
        decodedSlot = slotStart
        // The slot we came in half way: nothing complete to decode.
        if firstTime, clock.index(at: slotStart) < bufferStart { return end }
        guard !s.paused else { return end }
        let skip = settings.withLock { st -> Bool in
            let k = Self.key(slotStart)
            st.skipped = st.skipped.filter { $0 >= k - 600_000 }   // forget old ones
            return st.skipped.remove(k) != nil
        }
        guard !skip else { return end }

        let first = clock.index(at: slotStart - Self.preRoll)
        let count = Int((p.slotSeconds + Self.preRoll) * Double(sampleRate))
        var slot = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let j = first + i - bufferStart
            if j >= 0 && j < buffer.count { slot[i] = buffer[j] }
        }
        let rate = sampleRate, own = s.ownCall, onSlot = self.onSlot
        let audio = slot
        decodeQueue.async {
            if !own.isEmpty { FTxCodec.remember(callsign: own) }
            let decodes = FTxCodec.decode(audio, sampleRate: rate, protocol: p).map {
                FTxDecode(text: $0.text, snr: $0.snr, dt: $0.dt - Self.preRoll, frequency: $0.frequency)
            }
            FTxCodec.ageCallsigns()
            onSlot(FTxSlotResult(slotStart: slotStart, ftxProtocol: p, decodes: decodes))
        }
        return end
    }

    /// Starts again (a new connection).
    public func reset() {
        clock.reset()
        buffer = []
        bufferStart = 0
        decodedSlot = nil
    }
}
