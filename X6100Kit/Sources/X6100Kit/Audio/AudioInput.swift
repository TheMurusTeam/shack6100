#if canImport(AVFoundation)
import AVFoundation
import Synchronization

/// Captures the default input device (the system microphone) for transmit
/// audio: converted to 16-bit mono PCM at the radio's sample rate and
/// handed out in fixed chunks, with the chunk's peak level.
///
/// The chunks are delivered on the audio thread; the transport sends them
/// from there, so the UI never delays them.
@MainActor
public final class AudioInput {
    private let engine = AVAudioEngine()
    private var tapInstalled = false
    private let gainBox = Gain()

    public init() {}

    /// Linear gain applied to the samples before they are sent (and
    /// before the peak is measured), clipped to 16 bits. Can be changed
    /// while capturing.
    public var gain: Float {
        get { gainBox.value.withLock { $0 } }
        set { gainBox.value.withLock { $0 = max(0, newValue) } }
    }

    /// Read by the audio thread, written by the UI.
    private final class Gain: Sendable {
        let value = Mutex<Float>(1)
    }

    public var isRunning: Bool { engine.isRunning }

    /// Microphone access: true when allowed. Asks the user the first time.
    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// Starts capturing. `onChunk(samples, peak)`: `chunk` samples at
    /// `sampleRate`, peak 0…1 of the chunk.
    public func start(sampleRate: Double, chunk: Int,
                      onChunk: @escaping @Sendable (_ samples: [Int16], _ peak: Float) -> Void) throws {
        stop()
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            throw AudioOutputError(description: "No microphone")
        }
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate,
                                            channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw AudioOutputError(description: "Microphone format not supported")
        }
        Self.installTap(on: input, format: inFormat, converter: converter, outFormat: outFormat,
                        chunk: chunk, gain: gainBox, onChunk: onChunk)
        tapInstalled = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
    }

    /// Samples converted but not yet sent (less than a chunk). Touched only
    /// by the tap, which AVAudioEngine calls on one thread at a time.
    private final class Pending: @unchecked Sendable {
        var samples: [Int16] = []
    }

    /// Built outside the main actor: the tap runs on the audio thread.
    private nonisolated static func installTap(on input: AVAudioInputNode, format: AVAudioFormat,
                                               converter: AVAudioConverter, outFormat: AVAudioFormat,
                                               chunk: Int, gain: Gain,
                                               onChunk: @escaping @Sendable ([Int16], Float) -> Void) {
        let pending = Pending()
        let ratio = outFormat.sampleRate / format.sampleRate
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
            var given = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if given {
                    status.pointee = .noDataNow
                    return nil
                }
                given = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, let data = out.int16ChannelData?[0] else { return }
            pending.samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
            while pending.samples.count >= chunk {
                var samples = Array(pending.samples.prefix(chunk))
                pending.samples.removeFirst(chunk)
                let g = gain.value.withLock { $0 }
                if g != 1 {
                    for i in samples.indices {
                        let v = (Float(samples[i]) * g).rounded()
                        samples[i] = Int16(min(max(v, -32768), 32767))
                    }
                }
                var peak: Int32 = 0
                for v in samples { peak = max(peak, abs(Int32(v))) }
                onChunk(samples, Float(peak) / 32768)
            }
        }
    }
}
#endif
