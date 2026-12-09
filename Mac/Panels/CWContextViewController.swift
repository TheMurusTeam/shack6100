import AppKit
import ShackCore
import X6100Kit

/// Context panel of the CW app (receive only for now), under the full
/// scope as in PHONE (without the broadcast strip). Left: the decoded text
/// (the 1KO125 firmware's CW decoder, X6100Kit CWReceiver) with Clear, the
/// measured speed and tone, and the threshold; right: the audio zoom around
/// the pitch to centre a signal (click it, or the scroll wheel).
///
/// Opening it puts the radio in CW (CW-R stays CW-R); filter and frequency
/// stay free. Leaving it puts back the mode the radio had.
///
/// XIB: CWContextViewController.xib (1004 × 172)
///   - textView:         NSTextView (in its scroll view), not editable
///   - clearButton:      NSButton → clearText(_:)
///   - statusLabel:      NSTextField ("24 WPM · 712 Hz")
///   - thresholdSlider:  NSSlider (continuous) → thresholdChanged(_:)
///   - thresholdLabel:   NSTextField ("Threshold 8 dB")
///   - tuningView:       Custom View, class CWTuningView
final class CWContextViewController: PanelViewController {
    @IBOutlet weak var textView: NSTextView?
    private let callsignMenu = CallsignTextMenu()
    @IBOutlet weak var clearButton: NSButton?
    @IBOutlet weak var statusLabel: NSTextField?
    @IBOutlet weak var thresholdSlider: NSSlider?
    @IBOutlet weak var thresholdLabel: NSTextField?
    @IBOutlet weak var tuningView: CWTuningView?

    static let maxText = 64 * 1024
    private static let thresholdKey = "CWThreshold"
    /// Kept while another app is shown, until quitting.
    private static var savedText = ""

    private var receiver: CWReceiver?
    private let zoom = ZoomSpectrum()
    private var timer: Timer?
    private var ticks = 0
    private var signalOn = false
    private var closed = false

    override func viewDidLoad() {
        super.viewDidLoad()
        textView?.isEditable = false
        textView?.delegate = callsignMenu            // right-click: QRZ.COM
        if let tv = textView, !Self.savedText.isEmpty {
            tv.string = Self.savedText
            tv.scrollToEndOfDocument(nil)
        }
        let threshold = UserDefaults.standard.object(forKey: Self.thresholdKey) as? Float ?? CWReceiver.defaultThreshold
        if let s = thresholdSlider {
            s.minValue = Double(CWReceiver.thresholdRange.lowerBound)
            s.maxValue = Double(CWReceiver.thresholdRange.upperBound)
            s.isContinuous = true
            s.doubleValue = Double(threshold)
        }
        updateThresholdLabel(threshold)
        statusLabel?.stringValue = ""

        let receiver = CWReceiver(onText: { [weak self] text in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.append(text) } }
        }, onSignal: { [weak self] on in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.signalOn = on } }
        })
        receiver.setThreshold(threshold)
        self.receiver = receiver
        radio.audio.setSink { samples in receiver.process(samples) }

        tuningView?.onTune = { [weak self] hz in self?.centre(onAudio: hz) }
        tuningView?.onNudge = { [weak self] hz in self?.moveDial(by: hz) }

        // CW (CW-R stays), 500 Hz on the pitch, DSP off (NR, NB, notch, AINR).
        AppModel.shared.setNoiseReduction(false)
        AppModel.shared.session.enter(.cw)
        updatePitch()

        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    override func panelWillClose() {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        timer = nil
        radio.audio.setSink(nil)
        Self.savedText = textView?.string ?? ""
        AppModel.shared.session.exit()
    }

    // MARK: Text

    private func append(_ text: String) {
        guard !closed, !text.isEmpty, let tv = textView, let storage = tv.textStorage else { return }
        var atBottom = true
        if let clip = tv.enclosingScrollView?.contentView {
            atBottom = clip.bounds.maxY >= tv.frame.maxY - 30
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: tv.font ?? NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
            .foregroundColor: tv.textColor ?? NSColor.textColor,
        ]
        storage.append(NSAttributedString(string: text, attributes: attributes))
        if storage.length > Self.maxText {
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - Self.maxText))
        }
        if atBottom { tv.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
    }

    @IBAction func clearText(_ sender: Any?) {
        textView?.string = ""
        Self.savedText = ""
    }

    // MARK: Threshold

    @IBAction func thresholdChanged(_ sender: NSSlider) {
        let db = Float(sender.doubleValue.rounded())
        receiver?.setThreshold(db)
        UserDefaults.standard.set(db, forKey: Self.thresholdKey)
        updateThresholdLabel(db)
    }

    private func updateThresholdLabel(_ db: Float) {
        thresholdLabel?.stringValue = String(format: "Threshold %.0f dB", db)
    }

    // MARK: Tuning

    /// The radio's pitch; before it is known, the middle of the filter.
    private var pitch: Double {
        if let p = radio.cwPitch { return Double(p) }
        if let e = radio.filterEdges { return Double(e.low + e.high) / 2 }
        return 600
    }

    /// The span (pitch ± 400 Hz), the filter, and where the decoder looks.
    private func updatePitch() {
        let p = pitch
        let e = radio.filterEdges
        let fl = Double(e?.low ?? Int(p) - 250), fh = Double(e?.high ?? Int(p) + 250)
        tuningView?.setPitch(p, filterLow: fl, filterHigh: fh, low: max(100, p - 400), high: p + 400)
        receiver?.setBand(low: Float(fl), high: Float(fh))
    }

    private func tick() {
        guard !closed else { return }
        renderTuning()
        ticks += 1
        guard ticks % 10 == 0, let r = receiver else { return }        // twice a second
        let wpm = r.wpm, tone = r.tone
        tuningView?.setTone(signalOn ? Double(tone) : nil)
        statusLabel?.stringValue = wpm > 0
            ? String(format: "%.0f WPM · %.0f Hz", wpm, tone) + (signalOn ? "" : "  (no signal)")
            : (signalOn ? String(format: "%.0f Hz", tone) : "No signal")
    }

    private func renderTuning() {
        guard let tv = tuningView, radio.state.isConnected, view.window != nil else { return }
        let audio = radio.audio.buffer.latestPlayed(zoom.fftSize)
        tv.add(spectrum: zoom.spectrum(audio, low: tv.low, high: tv.high, columns: max(64, Int(tv.bounds.width))))
    }

    /// Clicked signal (audio Hz) → retune so it sits on the pitch.
    private func centre(onAudio hz: Double) {
        moveDial(by: hz - pitch)
    }

    /// A signal `audioHz` higher in the audio is higher in frequency in CW,
    /// lower in CW-R.
    private func moveDial(by audioHz: Double) {
        guard let dial = radio.frequency else { return }
        let delta = Int(audioHz.rounded())
        radio.setFrequency(radio.mode == .cwr ? dial - delta : dial + delta)
    }

    // MARK: RadioObserver

    override func radioDidUpdateFilter(_ radio: Radio) {
        updatePitch()
    }

    override func radioDidUpdateMode(_ radio: Radio) {
        updatePitch()
    }

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected { tuningView?.clear() }
    }
}
