#if canImport(AVFoundation)
import AVFoundation

/// Plays the radio's receive audio on the default output device.
///
/// An AVAudioSourceNode pulls from the jitter buffer at 16 kHz; the engine's
/// mixer converts to the device rate. If the output device changes
/// (headphones plugged in, another device chosen) the engine stops and is
/// restarted here.
@MainActor
public final class AudioOutput {
    private let engine = AVAudioEngine()
    private let buffer: AudioJitterBuffer
    private var source: AVAudioSourceNode?
    private var configurationObserver: NSObjectProtocol?

    public init(buffer: AudioJitterBuffer) {
        self.buffer = buffer
    }

    /// 0...1, applied by the main mixer.
    public var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    public var isRunning: Bool { engine.isRunning }

    public func start() throws {
        if source == nil {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: buffer.sampleRate, channels: 1) else {
                throw AudioOutputError(description: "Unsupported audio format")
            }
            let node = Self.makeSourceNode(format: format, buffer: buffer)
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            source = node

            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.source != nil, !self.engine.isRunning else { return }
                    try? self.engine.start()
                }
            }
        }
        buffer.reset()
        engine.prepare()
        try engine.start()
    }

    /// Built outside the main actor: the render block runs on the real-time
    /// audio thread and must not inherit main-actor isolation.
    private nonisolated static func makeSourceNode(format: AVAudioFormat, buffer: AudioJitterBuffer) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let list = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let first = list.first, let data = first.mData else { return noErr }
            buffer.read(into: data.assumingMemoryBound(to: Float.self), count: Int(frameCount))
            return noErr
        }
    }

    public func stop() {
        engine.stop()
        if let source {
            engine.detach(source)
        }
        source = nil
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
    }
}

public struct AudioOutputError: Error, CustomStringConvertible {
    public let description: String
}
#endif
