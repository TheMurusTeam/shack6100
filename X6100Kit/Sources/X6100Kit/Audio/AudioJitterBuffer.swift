import Synchronization

/// FIFO between the network (packets arriving in bursts, with WiFi jitter)
/// and the audio output (pulling fixed-size buffers on a real-time thread).
///
/// Playback starts once `targetLatency` worth of audio is queued. On an
/// underrun the output plays silence and waits for the buffer to refill to
/// the target. If the queue grows past `maxLatency` (the radio's clock is a
/// little faster than the Mac's, or a burst arrived) it is cut back to the
/// target, so latency never creeps up.
public final class AudioJitterBuffer: Sendable {
    public struct Statistics: Sendable, Equatable {
        public var buffered: Int
        public var underruns: Int
        public var overflows: Int
    }

    private struct State {
        var ring: [Float]
        var readIndex = 0
        var count = 0
        var primed = false
        var underruns = 0
        var overflows = 0
        // What was handed to the output, newest last (for the AF scopes).
        var played: [Float]
        var playedPos = 0          // total samples written to `played`

        mutating func record(_ p: UnsafeMutablePointer<Float>, _ n: Int) {
            let capacity = played.count
            for i in 0..<n { played[(playedPos + i) % capacity] = p[i] }
            playedPos += n
        }

        mutating func append(_ v: Float) {
            let capacity = ring.count
            if count == capacity {          // full: drop the oldest sample
                readIndex = (readIndex + 1) % capacity
                count -= 1
            }
            ring[(readIndex + count) % capacity] = v
            count += 1
        }

        mutating func drop(_ n: Int) {
            let n = min(n, count)
            readIndex = (readIndex + n) % ring.count
            count -= n
        }
    }

    /// Samples of played audio kept for `latestPlayed`.
    public static let playedCapacity = 8192

    public let sampleRate: Double
    public let targetSamples: Int
    public let maxSamples: Int
    private let state: Mutex<State>

    public init(sampleRate: Double = 16_000, targetLatency: Double = 0.2, maxLatency: Double = 0.6) {
        self.sampleRate = sampleRate
        targetSamples = Int(sampleRate * targetLatency)
        maxSamples = max(Int(sampleRate * maxLatency), targetSamples * 2)
        state = Mutex(State(ring: [Float](repeating: 0, count: maxSamples + Int(sampleRate)),
                            played: [Float](repeating: 0, count: Self.playedCapacity)))
    }

    /// 16-bit PCM from the radio.
    public func write(_ samples: [Int16]) {
        let target = targetSamples, limit = maxSamples
        state.withLock { s in
            for v in samples { s.append(Float(v) / 32768) }
            if s.count > limit {
                s.drop(s.count - target)
                s.overflows += 1
            }
        }
    }

    /// Fills a gap left by lost packets, so the timing stays right.
    public func writeSilence(_ count: Int) {
        guard count > 0 else { return }
        state.withLock { s in
            for _ in 0..<count { s.append(0) }
        }
    }

    /// Called by the audio output. Always fills `count` samples.
    public func read(into out: UnsafeMutablePointer<Float>, count: Int) {
        let target = targetSamples
        state.withLock { s in
            if !s.primed {
                guard s.count >= target else {
                    out.update(repeating: 0, count: count)
                    s.record(out, count)
                    return
                }
                s.primed = true
            }
            let n = min(count, s.count)
            let capacity = s.ring.count
            for i in 0..<n {
                out[i] = s.ring[(s.readIndex + i) % capacity]
            }
            s.drop(n)
            if n < count {
                (out + n).update(repeating: 0, count: count - n)
                s.primed = false
                s.underruns += 1
            }
            s.record(out, count)
        }
    }

    /// The last `count` samples handed to the output (what is being heard),
    /// oldest first. Zeros before playback started.
    public func latestPlayed(_ count: Int) -> [Float] {
        let count = min(count, Self.playedCapacity)
        return state.withLock { s in
            let capacity = s.played.count
            let start = s.playedPos - count + capacity * 2
            return (0..<count).map { s.played[(start + $0) % capacity] }
        }
    }

    public func reset() {
        state.withLock { s in
            for i in s.played.indices { s.played[i] = 0 }
            s.readIndex = 0
            s.count = 0
            s.primed = false
            s.underruns = 0
            s.overflows = 0
        }
    }

    public var statistics: Statistics {
        state.withLock { Statistics(buffered: $0.count, underruns: $0.underruns, overflows: $0.overflows) }
    }
}
