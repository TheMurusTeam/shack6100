import Foundation
import X6100Kit

/// The CW app without its views (receive only), for the iPad (the Mac has
/// its own copy in CWContextViewController for now): decodes the receive
/// audio (the 1KO125 firmware's decoder, CWReceiver), keeps the threshold,
/// makes the tuning display's spectrum around the pitch, and retunes to
/// bring a signal onto the pitch.
///
/// While it runs the radio is in CW (CW-R stays CW-R) with a 500 Hz filter
/// on the pitch and the DSP off (NR, NB, notch, AINR) (AppModel's settings session); `stop()`
/// gives the radio back.
@MainActor
public final class CWSession: RadioObserver {
    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    // MARK: What the views get

    /// Text decoded.
    public var onText: ((String) -> Void)?
    /// A new spectrum for the tuning display (dB per column).
    public var onSpectrum: (([Float]) -> Void)?
    /// The pitch, the filter and the span to show (audio Hz).
    public var onPitch: ((_ pitch: Double, _ filterLow: Double, _ filterHigh: Double,
                          _ low: Double, _ high: Double) -> Void)?
    /// Twice a second: speed and tone (`status`), and the tone while a
    /// signal is heard (nil: none).
    public var onStatus: ((_ status: String, _ tone: Double?) -> Void)?
    /// The radio disconnected.
    public var onDisconnect: (() -> Void)?

    /// Columns of the tuning display's spectrum (its width).
    public var spectrumColumns = 360
    /// Whether the tuning display is on screen (else no spectrum is made).
    public var spectrumVisible: () -> Bool = { true }

    // MARK: State

    public static let maxText = 64 * 1024
    /// The text decoded, kept while another app is shown, until quitting.
    public static var savedText = ""

    /// The decoder's threshold (dB), kept.
    public private(set) var threshold: Float = CWSession.loadThreshold()
    /// The span the tuning display shows (audio Hz).
    public private(set) var low: Double = 200
    public private(set) var high: Double = 1000

    private var receiver: CWReceiver?
    private let zoom = ZoomSpectrum()
    private var timer: Timer?
    private var ticks = 0
    private var signalOn = false
    private var running = false

    public init() {}

    // MARK: Start and stop

    public func start() {
        guard !running else { return }
        running = true
        let ref = WeakRef(self)
        let receiver = CWReceiver(onText: { text in
            DispatchQueue.main.async { MainActor.assumeIsolated { ref.value?.received(text) } }
        }, onSignal: { on in
            DispatchQueue.main.async { MainActor.assumeIsolated { ref.value?.signalOn = on } }
        })
        receiver.setThreshold(threshold)
        self.receiver = receiver
        radio.audio.setSink { samples in receiver.process(samples) }
        radio.addObserver(self)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // CW (CW-R stays), 500 Hz on the pitch, the radio's NR, NB and notch
        // off; the app's AINR off too, as in the digital apps.
        model.setNoiseReduction(false)
        model.session.enter(.cw)
        updatePitch()
    }

    public func stop() {
        guard running else { return }
        running = false
        timer?.invalidate()
        timer = nil
        radio.audio.setSink(nil)
        radio.removeObserver(self)
        receiver = nil
        model.session.exit()
    }

    // MARK: Text

    private func received(_ text: String) {
        guard running, !text.isEmpty else { return }
        Self.savedText += text
        if Self.savedText.count > Self.maxText { Self.savedText = String(Self.savedText.suffix(Self.maxText)) }
        onText?(text)
    }

    public func clearText() {
        Self.savedText = ""
    }

    // MARK: Threshold

    public static let thresholdRange = CWReceiver.thresholdRange

    public func setThreshold(_ db: Float) {
        let v = min(max(db.rounded(), Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
        threshold = v
        receiver?.setThreshold(v)
        UserDefaults.standard.set(v, forKey: Self.thresholdKey)
    }

    private static let thresholdKey = "CWThreshold"

    private static func loadThreshold() -> Float {
        UserDefaults.standard.object(forKey: thresholdKey) as? Float ?? CWReceiver.defaultThreshold
    }

    // MARK: Tuning

    /// The radio's pitch; before it is known, the middle of the filter.
    public var pitch: Double {
        if let p = radio.cwPitch { return Double(p) }
        if let e = radio.filterEdges { return Double(e.low + e.high) / 2 }
        return 600
    }

    /// The span (pitch ± 400 Hz), the filter, and where the decoder looks.
    private func updatePitch() {
        let p = pitch
        let e = radio.filterEdges
        let fl = Double(e?.low ?? Int(p) - 250), fh = Double(e?.high ?? Int(p) + 250)
        low = max(100, p - 400)
        high = p + 400
        onPitch?(p, fl, fh, low, high)
        receiver?.setBand(low: Float(fl), high: Float(fh))
    }

    private func tick() {
        guard running else { return }
        renderSpectrum()
        ticks += 1
        guard ticks % 10 == 0, let r = receiver else { return }        // twice a second
        let wpm = r.wpm, tone = r.tone
        let status = wpm > 0
            ? String(format: "%.0f WPM · %.0f Hz", wpm, tone) + (signalOn ? "" : "  (no signal)")
            : (signalOn ? String(format: "%.0f Hz", tone) : "No signal")
        onStatus?(status, signalOn ? Double(tone) : nil)
    }

    private func renderSpectrum() {
        guard let onSpectrum, radio.state.isConnected, spectrumVisible() else { return }
        let audio = radio.audio.buffer.latestPlayed(zoom.fftSize)
        onSpectrum(zoom.spectrum(audio, low: low, high: high, columns: max(64, spectrumColumns)))
    }

    /// A signal at `hz` (audio) → retune so it sits on the pitch.
    public func centre(onAudio hz: Double) {
        moveDial(by: hz - pitch)
    }

    /// A signal `audioHz` higher in the audio is higher in frequency in CW,
    /// lower in CW-R.
    public func moveDial(by audioHz: Double) {
        guard let dial = radio.frequency else { return }
        let delta = Int(audioHz.rounded())
        radio.setFrequency(radio.mode == .cwr ? dial - delta : dial + delta)
    }

    // MARK: RadioObserver

    public func radioDidUpdateFilter(_ radio: Radio) { updatePitch() }

    public func radioDidUpdateMode(_ radio: Radio) { updatePitch() }

    public func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected { onDisconnect?() }
    }
}
