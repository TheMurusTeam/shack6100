import AVFoundation
import ShackCore
import X6100Kit

/// The app's audio session: the radio's audio out and the microphone in
/// at the same time (phone TX). With UIBackgroundModes "audio" the app
/// keeps receiving in the background while the session is active.
/// The session is active only while connected, so opening the app does
/// not stop the user's music.
@MainActor
enum AudioSession {
    private static var observers: [NSObjectProtocol] = []

    static func configure() {
        do {
            // A2DP: Bluetooth headphones keep their full quality for
            // listening; the microphone is then the iPad's own.
            try AVAudioSession.sharedInstance().setCategory(
                .playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .defaultToSpeaker])
        } catch {
            NSLog("Audio session: \(error)")
        }
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil, queue: .main) { note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let began = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began
            MainActor.assumeIsolated { interruption(began: began) }
        })
        // The audio system restarted (rare): set everything up again.
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                configure()
                interruption(began: false)
            }
        })
    }

    /// Before connecting: the radio's audio starts right after.
    static func activate() throws {
        try AVAudioSession.sharedInstance().setActive(true)
    }

    /// After disconnecting: other apps' audio can play again.
    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// A call or Siri took the audio: never stay in TX; when they are done,
    /// the session and the receive audio start again.
    private static func interruption(began: Bool) {
        let radio = AppModel.shared.radio
        if began {
            radio.setTransmit(false)
        } else if radio.state.isConnected {
            try? activate()
            radio.resumeAudio()
        }
    }
}
