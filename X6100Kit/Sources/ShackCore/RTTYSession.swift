import Foundation
import Synchronization
import X6100Kit

/// The RTTY app without its views, shared by the Mac and the iPad:
/// decodes the receive audio (RTTYDecoder), keeps the settings, makes the
/// tuning display's spectrum, transmits a text (RTTYTransmission) and
/// echoes it as it goes out; receiving pauses meanwhile.
///
/// While it runs the radio is in USB-D with DSP off and an RTTY filter
/// (AppModel's settings session); `stop()` puts everything back.
@MainActor
public final class RTTYSession: RadioObserver {
    /// The radio mode RTTY works in.
    public static let radioMode = OperatingMode.usbData

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    // MARK: What the views get

    /// Text received.
    public var onReceived: ((String) -> Void)?
    /// Text sent, as it goes out (or " [stopped]\n").
    public var onEcho: ((String) -> Void)?
    /// Transmitting stopped before the end: what was not sent.
    public var onUnsent: ((String) -> Void)?
    /// Mark/space energies from the decoder.
    public var onLevels: ((RTTYDecoder.Tuning) -> Void)?
    /// A new spectrum for the tuning display (dB per column).
    public var onSpectrum: (([Float]) -> Void)?
    /// Where the tones are and the span to show (audio Hz).
    public var onTones: ((_ mark: Double, _ space: Double, _ low: Double, _ high: Double) -> Void)?
    /// The settings changed (to show them), or a message started or ended.
    public var onState: (() -> Void)?
    /// The radio disconnected.
    public var onDisconnect: (() -> Void)?

    /// Columns of the tuning display's spectrum (its width).
    public var spectrumColumns = 400
    /// Whether the tuning display is on screen (else no spectrum is made).
    public var spectrumVisible: () -> Bool = { true }

    // MARK: State

    public private(set) var settings = RTTYSession.loadSettings()
    /// A message is on the air.
    public var isSending: Bool { sending != nil }
    /// The span the tuning display shows (audio Hz).
    public private(set) var low: Double = 400
    public private(set) var high: Double = 1200

    private var decoder: RTTYDecoder?
    private let zoom = ZoomSpectrum()
    private var timer: Timer?
    private var running = false
    /// The message on the air, and how far its echo has got.
    private var sending: RTTYTransmission?
    private var echoed = 0
    private var lastElapsed: Double?
    /// Receiving pauses while transmitting (the radio's receive audio
    /// then is not a signal to decode).
    private let rxGate = RXGate()

    private final class RXGate: Sendable {
        let paused = Mutex<Bool>(false)
    }

    public init() {}

    // MARK: Start and stop

    public func start() {
        guard !running else { return }
        running = true
        let ref = WeakRef(self)
        let decoder = RTTYDecoder(settings: settings, mode: Self.radioMode, onText: { text in
            DispatchQueue.main.async { MainActor.assumeIsolated { ref.value?.onReceived?(text) } }
        }, onTuning: { t in
            DispatchQueue.main.async { MainActor.assumeIsolated { ref.value?.onLevels?(t) } }
        })
        self.decoder = decoder
        let gate = rxGate
        radio.audio.setSink { samples in
            if gate.paused.withLock({ $0 }) { return }
            decoder.process(samples)
        }
        radio.addObserver(self)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.renderSpectrum()
                self?.advanceEcho()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        model.session.enter(mode: Self.radioMode, filter: settings.filterEdges)
        applySettings()
    }

    /// Leaving RTTY: stop transmitting and decoding, and put the radio back.
    public func stop() {
        guard running else { return }
        running = false
        if radio.transmitSource == .audio { radio.stopTransmit() }
        timer?.invalidate()
        timer = nil
        radio.audio.setSink(nil)
        radio.removeObserver(self)
        model.session.exit()
    }

    // MARK: Settings

    /// Presets as `RTTYPreset.all`; the one matching the settings, if any.
    public var presetIndex: Int? { RTTYPreset.all.firstIndex { $0.matches(settings) } }

    public func choosePreset(_ i: Int) {
        guard RTTYPreset.all.indices.contains(i) else { return }
        let p = RTTYPreset.all[i]
        settings.baud = p.baud
        settings.shift = p.shift
        settings.reverse = p.reverse
        settings.unshiftOnSpace = p.unshiftOnSpace
        applySettings()
    }

    public func setBaud(_ b: Double) {
        settings.baud = b
        applySettings()
    }

    public func setShift(_ s: Double) {
        settings.shift = s
        applySettings()
    }

    public func setReverse(_ r: Bool) {
        settings.reverse = r
        applySettings()
    }

    /// Unshift on space: back to letters after a space (off for DWD).
    public func setUnshiftOnSpace(_ u: Bool) {
        settings.unshiftOnSpace = u
        applySettings()
    }

    /// Settings to the decoder, the filter and the display.
    private func applySettings() {
        Self.saveSettings(settings)
        decoder?.configure(settings, mode: radio.mode ?? Self.radioMode)
        if running { model.session.setFilter(settings.filterEdges) }
        updateTones()
        onState?()
    }

    /// The span shown: the tones with room around them.
    private func updateTones() {
        let mode = radio.mode ?? Self.radioMode
        let half = max(300, settings.shift / 2 + 250)
        low = max(0, settings.center - half)
        high = settings.center + half
        onTones?(settings.toneHz(mark: true, mode: mode), settings.toneHz(mark: false, mode: mode), low, high)
    }

    // MARK: Tuning

    private func renderSpectrum() {
        guard let onSpectrum, radio.state.isConnected, spectrumVisible() else { return }
        let audio = radio.audio.buffer.latestPlayed(zoom.fftSize)
        onSpectrum(zoom.spectrum(audio, low: low, high: high, columns: max(64, spectrumColumns)))
    }

    /// A signal at this audio Hz (tapped or clicked): retune the radio so
    /// it sits between the markers.
    public func centre(onAudio hz: Double) {
        moveDial(by: hz - settings.center)
    }

    /// Moves the signal by `audioHz` in the audio band: the dial moves the
    /// same way in USB, the other way in LSB.
    public func moveDial(by audioHz: Double) {
        guard let dial = radio.frequency else { return }
        let lsb = radio.mode == .lsb || radio.mode == .lsbData
        let delta = Int(audioHz.rounded())
        radio.setFrequency(lsb ? dial - delta : dial + delta)
    }

    // MARK: Transmit

    /// A macro's text with the placeholders that have a value filled in.
    public func expand(_ macro: KeyboardMacro) -> String {
        KeyboardMacro.expand(macro.text, station: radio.station, dxCall: model.dxCall)
    }

    /// Sends `text`. Returns why it cannot (for the TX bar), or nil once
    /// transmitting has started.
    public func transmit(_ text: String, amplitude: Double) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Nothing to send" }
        if let missing = KeyboardMacro.placeholders(in: text).first {
            return missing == "<CALL>" ? "DX call missing" : "Missing \(missing)"
        }
        guard radio.canTransmit, !radio.transmitRequested else { return "Cannot transmit now" }
        let tx = RTTYTransmission(text: text, settings: settings, mode: radio.mode ?? Self.radioMode,
                                  sampleRate: radio.transmitSampleRate, amplitude: amplitude)
        guard tx.duration <= Radio.transmitLimit else {
            let s = Int(tx.duration.rounded())
            return String(format: "Too long: %d:%02d", s / 60, s % 60)
        }
        sending = tx
        echoed = 0
        lastElapsed = 0
        rxGate.paused.withLock { $0 = true }
        radio.startTransmit(.audio(tx.samples))
        guard radio.transmitRequested else {
            sending = nil
            rxGate.paused.withLock { $0 = false }
            return "Transmit refused"
        }
        onState?()
        return nil
    }

    /// The echo follows the time on the air.
    private func advanceEcho() {
        guard let tx = sending, let elapsed = radio.transmitElapsed else { return }
        lastElapsed = elapsed
        echo(upTo: elapsed, of: tx)
    }

    private func echo(upTo time: Double, of tx: RTTYTransmission) {
        var chars = ""
        while echoed < tx.echo.count, tx.echo[echoed].time <= time {
            chars.append(tx.echo[echoed].character)
            echoed += 1
        }
        if !chars.isEmpty { onEcho?(chars) }
    }

    /// Transmitting ended: by itself (the rest of the echo goes out), or
    /// stopped (what was not sent goes to `onUnsent`).
    private func transmitEnded() {
        guard let tx = sending else { return }
        sending = nil
        let finished = (lastElapsed ?? 0) >= tx.duration - 0.5
        if finished {
            echo(upTo: .infinity, of: tx)
        } else {
            let unsent = String(tx.echo[echoed...].map(\.character))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if echoed > 0 { onEcho?(" [stopped]\n") }
            if !unsent.isEmpty { onUnsent?(unsent) }
        }
        // The receiver's audio settles before decoding again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.sending == nil else { return }
                self.rxGate.paused.withLock { $0 = false }
            }
        }
        onState?()
    }

    // MARK: RadioObserver

    public func radioDidUpdateTransmit(_ radio: Radio) {
        if sending != nil, !radio.transmitRequested { transmitEnded() }
    }

    public func radioDidUpdateMode(_ radio: Radio) {
        decoder?.configure(settings, mode: radio.mode ?? Self.radioMode)
        updateTones()
    }

    public func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected { onDisconnect?() }
    }

    // MARK: Saved settings

    private static let defaultsKey = "RTTYSettings"

    private static func loadSettings() -> RTTYSettings {
        var s = RTTYSettings()
        if let d = UserDefaults.standard.dictionary(forKey: defaultsKey) {
            if let b = d["baud"] as? Double, RTTYSettings.baudRates.contains(b) { s.baud = b }
            if let sh = d["shift"] as? Double, RTTYSettings.shifts.contains(sh) { s.shift = sh }
            if let r = d["reverse"] as? Bool { s.reverse = r }
            if let u = d["usos"] as? Bool { s.unshiftOnSpace = u }
        }
        return s
    }

    private static func saveSettings(_ s: RTTYSettings) {
        UserDefaults.standard.set(["baud": s.baud, "shift": s.shift, "reverse": s.reverse, "usos": s.unshiftOnSpace],
                                  forKey: defaultsKey)
    }
}
