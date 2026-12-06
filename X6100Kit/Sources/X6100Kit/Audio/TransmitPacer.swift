#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch
import Synchronization

/// Plays generated transmit audio (RTTY, FT8, SSTV, test tones) to the
/// radio in real time: fixed chunks, paced by the clock on a queue of its
/// own, so a busy main thread cannot starve the radio's player (a gap in
/// the audio is a broken character in RTTY, a broken line in SSTV).
///
/// It keeps `lead` seconds of audio ahead of real time; the firmware's
/// player buffers that much without trouble. When everything has been
/// played (sent, plus the time to play it) `finished` is called once.
/// One pacer per transmission.
///
/// @unchecked Sendable: `timer` is set once in init, and a dispatch
/// source can be resumed and cancelled from any thread; the progress lives
/// in the Mutex.
final class TransmitPacer: @unchecked Sendable {
    /// Audio to play and how, fixed for the whole transmission.
    struct Plan: Sendable {
        var samples: [Int16]
        var sampleRate: Double
        var chunk: Int
        var lead: Double
        /// Changed while playing (the ALC loop of FT8): applied from the
        /// next chunk, ramped across it so there is no click.
        var gain: TransmitGain? = nil
    }

    private let queue = DispatchQueue(label: "X6100Kit.TransmitPacer", qos: .userInteractive)
    private let timer: DispatchSourceTimer
    private let progress = Mutex<Progress>(Progress())

    private struct Progress {
        var stopped = false
        var sent = 0
        var startNanos: UInt64 = 0
        var lastGain: Float = 1
    }

    /// `send` gets each chunk with its peak level 0…1 (the last one padded
    /// with silence); both closures run on the pacer's queue. `finished`
    /// is not called after `stop()`.
    init(_ plan: Plan,
         send: @escaping @Sendable (_ samples: [Int16], _ peak: Float) -> Void,
         finished: @escaping @Sendable () -> Void) {
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        let total = plan.samples.count
        let duration = Double(total) / plan.sampleRate
        let timer = self.timer
        timer.setEventHandler { [weak self] in
            guard let self, let (start, alreadySent) = self.progress.withLock({ p -> (UInt64, Int)? in
                p.stopped ? nil : (p.startNanos, p.sent)
            }) else { return }
            var sent = alreadySent
            var lastGain = self.progress.withLock { $0.lastGain }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            let target = min(total, Int((elapsed + plan.lead) * plan.sampleRate))
            while sent < total && sent < target {
                let end = min(sent + plan.chunk, total)
                var chunk = Array(plan.samples[sent..<end])
                if chunk.count < plan.chunk { chunk += [Int16](repeating: 0, count: plan.chunk - chunk.count) }
                if let gain = plan.gain {
                    let g = gain.linear
                    if g != 1 || lastGain != 1 {
                        let n = Float(chunk.count)
                        for i in chunk.indices {
                            let k = lastGain + (g - lastGain) * Float(i + 1) / n
                            chunk[i] = Int16(max(-32767, min(32767, Float(chunk[i]) * k)))
                        }
                    }
                    lastGain = g
                }
                sent = end
                send(chunk, TransmitPacer.peak(chunk))
            }
            let done = sent >= total && elapsed >= duration
            self.progress.withLock {
                $0.sent = sent
                $0.lastGain = lastGain
                if done { $0.stopped = true }
            }
            if done {
                timer.cancel()
                finished()
            }
        }
    }

    /// Starts at once (call once).
    func start() {
        let now = DispatchTime.now().uptimeNanoseconds
        progress.withLock { $0.startNanos = now }
        timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        timer.resume()
    }

    /// Stops; when it returns nothing more is sent. Not from the pacer's
    /// own queue.
    func stop() {
        progress.withLock { $0.stopped = true }
        timer.cancel()
        queue.sync {}   // waits for a chunk being sent right now
    }

    static func peak(_ samples: [Int16]) -> Float {
        var m: Int32 = 0
        for s in samples { m = max(m, abs(Int32(s))) }
        return Float(m) / 32768
    }
}

/// A gain in dB that can be changed while a transmission plays.
public final class TransmitGain: Sendable {
    private let value = Mutex<Float>(1)

    public init(dB: Double = 0) { set(dB: dB) }

    public func set(dB: Double) {
        let g = Float(pow(10, dB / 20))
        value.withLock { $0 = g }
    }

    var linear: Float { value.withLock { $0 } }
}
