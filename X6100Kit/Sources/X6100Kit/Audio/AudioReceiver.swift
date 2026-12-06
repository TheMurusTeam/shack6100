import Dispatch
import Synchronization

/// Receive side of the audio stream: puts packets in order into the jitter
/// buffer, drops late or duplicate ones and replaces lost ones with silence
/// of the same length.
///
/// Called on the transport's queue; the output reads `buffer` on the audio
/// thread.
public final class AudioReceiver: Sendable {
    public struct Statistics: Sendable, Equatable {
        public var packets = 0
        public var samples = 0
        public var lost = 0
        public var late = 0

        public init() {}
    }

    private struct State {
        var expected: UInt16?
        var lastPacketSamples = 0
        var stats = Statistics()
    }

    public let buffer: AudioJitterBuffer
    /// Repairs the radio's clipped peaks in what is heard (not in what the
    /// decoders get); on by default.
    public let declipper = Declipper()
    /// What is heard is processed here (declipper, AI noise reduction), in
    /// order, off the transport's queue: heavy work there would delay the
    /// CI-V frames (the scope stuttered).
    private let playbackQueue = DispatchQueue(label: "X6100Kit.AudioReceiver.playback", qos: .userInitiated)
    private let state = Mutex(State())
    /// In a box: a closure kept directly in the Mutex was re-wrapped in a
    /// new conversion thunk at every read (inout write-back through the
    /// generic storage), so each packet added a level of calls until the
    /// stack of the audio queue overflowed after a few minutes.
    private final class Sink: Sendable {
        let handler: @Sendable ([Int16]) -> Void
        init(_ handler: @escaping @Sendable ([Int16]) -> Void) { self.handler = handler }
    }
    private let sink = Mutex<Sink?>(nil)
    /// What is heard goes through this first (AI noise reduction); the
    /// decoders' sink gets the original. Boxed like the sink.
    private final class Processor: Sendable {
        let process: @Sendable ([Int16]) -> [Int16]
        init(_ process: @escaping @Sendable ([Int16]) -> [Int16]) { self.process = process }
    }
    private let processor = Mutex<Processor?>(nil)

    /// A jump larger than this many packets is treated as a restart of the
    /// stream (the firmware resets its counter on every audio handshake).
    private static let maxGap = 50

    public init(buffer: AudioJitterBuffer = AudioJitterBuffer()) {
        self.buffer = buffer
    }

    public func receive(_ samples: [Int16], sequence: UInt16) {
        let silence: Int? = state.withLock { s in
            s.stats.packets += 1
            guard let expected = s.expected else {
                s.expected = sequence &+ 1
                s.lastPacketSamples = samples.count
                s.stats.samples += samples.count
                return 0
            }
            let delta = Int(Int16(bitPattern: sequence &- expected))
            if delta < -Self.maxGap {
                // Far behind: the stream restarted (reconnection).
                s.expected = sequence &+ 1
                s.lastPacketSamples = samples.count
                s.stats.samples += samples.count
                return 0
            }
            if delta < 0 {
                s.stats.late += 1
                return nil
            }
            s.expected = sequence &+ 1
            let missing = delta > Self.maxGap ? 0 : delta
            let fill = missing * s.lastPacketSamples
            s.stats.lost += missing
            s.stats.samples += samples.count
            s.lastPacketSamples = samples.count
            return fill
        }
        guard let silence else { return }
        // Lost packets go through as silence, to keep the timing.
        let input = silence > 0 ? [Int16](repeating: 0, count: silence) + samples : samples
        playbackQueue.async { [self] in
            let heard = declipper.process(input)
            if let processor = processor.withLock({ $0 }) {
                buffer.write(processor.process(heard))
            } else {
                buffer.write(heard)
            }
        }
        if let sink = sink.withLock({ $0 }) {
            if silence > 0 { sink.handler([Int16](repeating: 0, count: silence)) }
            sink.handler(samples)
        }
    }

    /// Receives the stream in order, as it goes into the jitter buffer (lost
    /// packets as silence): for decoders, which need every sample. Called
    /// on the transport's queue. nil removes it.
    public func setSink(_ handler: (@Sendable ([Int16]) -> Void)?) {
        let box = handler.map(Sink.init)
        sink.withLock { $0 = box }
    }

    /// Processes what is heard (not what the decoders get): called on the
    /// transport's queue with each packet; it may return fewer or more
    /// samples than it got (a delay). nil removes it.
    public func setPlaybackProcessor(_ process: (@Sendable ([Int16]) -> [Int16])?) {
        let box = process.map(Processor.init)
        processor.withLock { $0 = box }
    }

    /// Waits until what was received has gone into the jitter buffer.
    func drainPlayback() { playbackQueue.sync {} }

    public func reset() {
        state.withLock { $0 = State() }
        playbackQueue.sync {}       // what was queued has been written
        declipper.reset()
        buffer.reset()
    }

    public var statistics: Statistics {
        state.withLock { $0.stats }
    }
}
