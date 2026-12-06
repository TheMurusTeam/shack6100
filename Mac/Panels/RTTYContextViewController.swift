import AppKit
import ShackCore
import Synchronization
import X6100Kit

/// Context panel of the RTTY app. Left: the tuning display (audio zoom
/// with the mark/space markers; click a signal to centre it) and the
/// settings; right: the received text and the text to send.
///
/// Transmitting is started from the RTTY TX bar in the footer
/// (RTTYTXBarViewController): it calls `transmit(amplitude:)`, and the
/// macros go into the TX text with `insertMacro(_:)`. What is sent is
/// echoed in the receive text in `echoColor`, as it goes out; receiving
/// pauses meanwhile. Double-click a callsign in the received text to put
/// it in the DX field.
///
/// While it is open the radio is in USB-D with DSP off and an RTTY filter
/// (AppModel's settings session); on leaving everything goes back.
///
/// XIB: RTTYContextViewController.xib
///   - tuningView:    Custom View, class RTTYTuningView
///   - presetPopup:   NSPopUpButton → presetChanged(_:)   (HAM, DWD…; "Custom")
///   - baudPopup:     NSPopUpButton → baudChanged(_:)
///   - shiftPopup:    NSPopUpButton → shiftChanged(_:)
///   - polarityPopup: NSPopUpButton → polarityChanged(_:) (Normal / Reverse)
///   - usosPopup:     NSPopUpButton → usosChanged(_:) (unshift on space:
///                    on for ham, off for DWD and other stations that do
///                    not send FIGS again after a space)
///   - rxTextView:    NSTextView (in its scroll view), not editable
///   - txTextView:    NSTextView (in its scroll view), the text to send
///   - clearButton:   NSButton → clearReceived(_:), optional
/// Popup items are filled in code.
final class RTTYContextViewController: PanelViewController {
    @IBOutlet weak var tuningView: RTTYTuningView?
    @IBOutlet weak var presetPopup: NSPopUpButton?
    @IBOutlet weak var baudPopup: NSPopUpButton?
    @IBOutlet weak var shiftPopup: NSPopUpButton?
    @IBOutlet weak var polarityPopup: NSPopUpButton?
    @IBOutlet weak var usosPopup: NSPopUpButton?
    @IBOutlet var rxTextView: NSTextView?
    private let callsignMenu = CallsignTextMenu()
    @IBOutlet var txTextView: NSTextView?
    @IBOutlet weak var clearButton: NSButton?

    /// The radio mode RTTY works in.
    static let radioMode = OperatingMode.usbData
    /// Received text kept (characters).
    private static let maxText = 50_000

    private var settings = RTTYContextViewController.loadSettings()
    private var decoder: RTTYDecoder?
    private let zoom = ZoomSpectrum()
    private var timer: Timer?
    private var closed = false

    /// Colour of the transmitted text in the receive window.
    static let echoColor = NSColor.systemRed
    /// The message on the air, and how far its echo has got.
    private var sending: RTTYTransmission?
    private var echoed = 0
    /// Receiving pauses while transmitting (the radio's receive audio
    /// then is not a signal to decode).
    private let rxGate = RXGate()

    private final class RXGate: Sendable {
        let paused = Mutex<Bool>(false)
    }

    /// The RX and TX text, kept while another app is shown, until quitting.
    private static var savedRX: NSAttributedString?
    private static var savedTX: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        fillPopups()
        rxTextView?.isEditable = false
        rxTextView?.delegate = callsignMenu          // right-click: QRZ.COM
        rxTextView?.font = rxTextView?.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
        if let tx = txTextView {
            tx.isEditable = true
            tx.isRichText = false
            tx.font = tx.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
            tx.isAutomaticQuoteSubstitutionEnabled = false
            tx.isAutomaticDashSubstitutionEnabled = false
            tx.isAutomaticTextReplacementEnabled = false
            tx.isAutomaticSpellingCorrectionEnabled = false
            tx.isContinuousSpellCheckingEnabled = false
        }
        if let rx = rxTextView {
            let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(rxDoubleClicked(_:)))
            doubleClick.numberOfClicksRequired = 2
            doubleClick.delaysPrimaryMouseButtonEvents = false
            rx.addGestureRecognizer(doubleClick)
        }
        restoreText()
        tuningView?.onTune = { [weak self] hz in self?.centre(onAudio: hz) }
        tuningView?.onNudge = { [weak self] hz in self?.moveDial(by: hz) }

        let decoder = RTTYDecoder(settings: settings, mode: Self.radioMode, onText: { [weak self] text in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(text) } }
        }, onTuning: { [weak self] t in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.tuningView?.setLevels(t) } }
        })
        self.decoder = decoder
        let gate = rxGate
        radio.audio.setSink { samples in
            if gate.paused.withLock({ $0 }) { return }
            decoder.process(samples)
        }

        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.renderTuning()
                self?.advanceEcho()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        AppModel.shared.session.enter(mode: Self.radioMode, filter: settings.filterEdges)
        applySettings()
    }

    /// Leaving RTTY: stop transmitting and decoding, and put the radio back.
    override func panelWillClose() {
        guard !closed else { return }
        closed = true
        if radio.transmitSource == .audio { radio.stopTransmit() }
        saveText()
        timer?.invalidate()
        timer = nil
        radio.audio.setSink(nil)
        AppModel.shared.session.exit()
    }

    // MARK: Settings

    private func fillPopups() {
        if let p = presetPopup {
            p.removeAllItems()
            p.addItem(withTitle: "Custom")
            p.lastItem?.tag = -1
            for (i, preset) in RTTYPreset.all.enumerated() {
                p.addItem(withTitle: preset.name)
                p.lastItem?.tag = i
            }
        }
        if let p = baudPopup {
            p.removeAllItems()
            for b in RTTYSettings.baudRates {
                p.addItem(withTitle: b == b.rounded() ? "\(Int(b)) bd" : "\(b) bd")
                p.lastItem?.representedObject = b
            }
        }
        if let p = shiftPopup {
            p.removeAllItems()
            for s in RTTYSettings.shifts {
                p.addItem(withTitle: "\(Int(s)) Hz")
                p.lastItem?.representedObject = s
            }
        }
        if let p = polarityPopup {
            p.removeAllItems()
            p.addItems(withTitles: ["Normal", "Reverse"])
        }
        if let p = usosPopup {
            p.removeAllItems()
            p.addItems(withTitles: ["USOS On", "USOS Off"])
            p.toolTip = "Unshift on space: back to letters after a space. Off for DWD."
        }
    }

    @IBAction func presetChanged(_ sender: NSPopUpButton) {
        let i = sender.selectedTag()
        guard RTTYPreset.all.indices.contains(i) else { return applySettings() }
        let p = RTTYPreset.all[i]
        settings.baud = p.baud
        settings.shift = p.shift
        settings.reverse = p.reverse
        settings.unshiftOnSpace = p.unshiftOnSpace
        applySettings()
    }

    @IBAction func baudChanged(_ sender: NSPopUpButton) {
        guard let b = sender.selectedItem?.representedObject as? Double else { return }
        settings.baud = b
        applySettings()
    }

    @IBAction func shiftChanged(_ sender: NSPopUpButton) {
        guard let s = sender.selectedItem?.representedObject as? Double else { return }
        settings.shift = s
        applySettings()
    }

    @IBAction func polarityChanged(_ sender: NSPopUpButton) {
        settings.reverse = sender.indexOfSelectedItem == 1
        applySettings()
    }

    @IBAction func usosChanged(_ sender: NSPopUpButton) {
        settings.unshiftOnSpace = sender.indexOfSelectedItem == 0
        applySettings()
    }

    @IBAction func clearReceived(_ sender: Any?) {
        rxTextView?.string = ""
        Self.savedRX = nil
    }

    /// The text of the last visit back in place, the end of it in view.
    private func restoreText() {
        if let rx = Self.savedRX, let tv = rxTextView, let storage = tv.textStorage {
            storage.setAttributedString(rx)
            DispatchQueue.main.async {
                tv.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
            }
        }
        if let tx = Self.savedTX { txTextView?.string = tx }
    }

    private func saveText() {
        if let storage = rxTextView?.textStorage {
            Self.savedRX = NSAttributedString(attributedString: storage)
        }
        Self.savedTX = txTextView?.string
    }

    /// Settings to the decoder, the filter, the display and the popups.
    private func applySettings() {
        Self.saveSettings(settings)
        decoder?.configure(settings, mode: radio.mode ?? Self.radioMode)
        AppModel.shared.session.setFilter(settings.filterEdges)
        updateTones()
        if let p = baudPopup, let i = RTTYSettings.baudRates.firstIndex(of: settings.baud) { p.selectItem(at: i) }
        if let p = shiftPopup, let i = RTTYSettings.shifts.firstIndex(of: settings.shift) { p.selectItem(at: i) }
        polarityPopup?.selectItem(at: settings.reverse ? 1 : 0)
        usosPopup?.selectItem(at: settings.unshiftOnSpace ? 0 : 1)
        let preset = RTTYPreset.all.firstIndex { $0.matches(settings) } ?? -1
        _ = presetPopup?.selectItem(withTag: preset)
    }

    /// The span shown: the tones with room around them.
    private func updateTones() {
        let mode = radio.mode ?? Self.radioMode
        let half = max(300, settings.shift / 2 + 250)
        let f = settings.filterEdges
        tuningView?.setFilter(low: Double(f.low), high: Double(f.high))
        tuningView?.setTones(mark: settings.toneHz(mark: true, mode: mode),
                             space: settings.toneHz(mark: false, mode: mode),
                             low: max(0, settings.center - half), high: settings.center + half)
    }

    // MARK: Tuning

    private func renderTuning() {
        guard let tuningView, radio.state.isConnected, view.window != nil else { return }
        let audio = radio.audio.buffer.latestPlayed(zoom.fftSize)
        let columns = max(64, Int(tuningView.bounds.width))
        tuningView.add(spectrum: zoom.spectrum(audio, low: tuningView.low, high: tuningView.high, columns: columns))
    }

    /// Clicked signal (audio Hz) → retune the radio so it sits between the
    /// markers.
    private func centre(onAudio hz: Double) {
        moveDial(by: hz - settings.center)
    }

    /// Moves the signal by `audioHz` in the audio band: the dial moves the
    /// same way in USB, the other way in LSB.
    private func moveDial(by audioHz: Double) {
        guard let dial = radio.frequency else { return }
        let lsb = radio.mode == .lsb || radio.mode == .lsbData
        let delta = Int(audioHz.rounded())
        radio.setFrequency(lsb ? dial - delta : dial + delta)
    }

    // MARK: Text

    private func received(_ text: String) {
        append(text, color: rxTextView?.textColor ?? .textColor)
    }

    /// Appends to the receive text, following it unless scrolled up.
    private func append(_ text: String, color: NSColor) {
        guard !text.isEmpty, let tv = rxTextView, let storage = tv.textStorage else { return }
        // Follow the text unless the user has scrolled up to read: at the
        // bottom (or with everything still visible) when the visible part
        // reaches the end of the text view.
        var atBottom = true
        if let clip = tv.enclosingScrollView?.contentView {
            atBottom = clip.bounds.maxY >= tv.frame.maxY - 30
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: tv.font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: color,
        ]
        storage.append(NSAttributedString(string: text, attributes: attributes))
        if storage.length > Self.maxText {
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - Self.maxText))
        }
        if atBottom { tv.scrollRangeToVisible(NSRange(location: storage.length, length: 0)) }
    }

    // MARK: Transmit

    /// Puts a macro's text in the TX text at the cursor (replacing the
    /// selection), with the placeholders that have a value filled in.
    func insertMacro(_ macro: KeyboardMacro) {
        guard let tv = txTextView else { return }
        let text = KeyboardMacro.expand(macro.text, station: radio.station, dxCall: model.dxCall)
        let range = tv.selectedRange()
        var insert = text
        // On a line of its own, after text already there.
        if range.location > 0, let s = tv.textStorage?.string as NSString?,
           s.character(at: range.location - 1) != 10 {
            insert = "\n" + insert
        }
        if tv.shouldChangeText(in: range, replacementString: insert) {
            tv.replaceCharacters(in: range, with: insert)
            tv.didChangeText()
        }
        view.window?.makeFirstResponder(tv)
    }

    /// Sends the TX text. Returns why it cannot (shown by the TX bar), or
    /// nil once transmitting has started.
    func transmit(amplitude: Double) -> String? {
        guard let tv = txTextView else { return "No TX text" }
        let text = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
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
        tv.string = ""
        updateControlsForTransmit()
        return nil
    }

    /// The echo follows the time on the air.
    private func advanceEcho() {
        guard let tx = sending, let elapsed = radio.transmitElapsed else { return }
        lastElapsed = elapsed
        appendEcho(upTo: elapsed, of: tx)
    }

    private func appendEcho(upTo time: Double, of tx: RTTYTransmission) {
        var chars = ""
        while echoed < tx.echo.count, tx.echo[echoed].time <= time {
            chars.append(tx.echo[echoed].character)
            echoed += 1
        }
        if !chars.isEmpty { append(chars, color: Self.echoColor) }
    }

    /// Transmitting ended: by itself (the rest of the echo goes out), or
    /// stopped (what was not sent goes back to the TX text).
    private func transmitEnded() {
        guard let tx = sending else { return }
        sending = nil
        let finished = (lastElapsed ?? 0) >= tx.duration - 0.5
        if finished {
            appendEcho(upTo: .infinity, of: tx)
        } else {
            let unsent = String(tx.echo[echoed...].map(\.character))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            append(echoed > 0 ? " [stopped]\n" : "", color: Self.echoColor)
            if !unsent.isEmpty, let tv = txTextView {
                tv.string = unsent + (tv.string.isEmpty ? "" : "\n" + tv.string)
            }
        }
        // The receiver's audio settles before decoding again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.sending == nil else { return }
                self.rxGate.paused.withLock { $0 = false }
            }
        }
        updateControlsForTransmit()
    }
    private var lastElapsed: Double?

    /// Settings are fixed while a message is on the air.
    private func updateControlsForTransmit() {
        let on = sending != nil
        for p in [presetPopup, baudPopup, shiftPopup, polarityPopup, usosPopup] { p?.isEnabled = !on }
    }

    /// Double-click on a callsign in the received text: it becomes the DX.
    @objc private func rxDoubleClicked(_ g: NSClickGestureRecognizer) {
        guard let tv = rxTextView, let storage = tv.textStorage, storage.length > 0 else { return }
        let point = g.location(in: tv)
        let index = tv.characterIndexForInsertion(at: point)
        guard index < storage.length else { return }
        var range = tv.selectionRange(forProposedRange: NSRange(location: index, length: 0), granularity: .selectByWord)
        // Words stop at "/": take portable suffixes and prefixes too.
        let s = storage.string as NSString
        let callChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/"))
        while range.location > 0, let u = UnicodeScalar(s.character(at: range.location - 1)), callChars.contains(u) {
            range.location -= 1; range.length += 1
        }
        while NSMaxRange(range) < s.length, let u = UnicodeScalar(s.character(at: NSMaxRange(range))), callChars.contains(u) {
            range.length += 1
        }
        let word = s.substring(with: range)
        guard KeyboardMacro.looksLikeCallsign(word) else { return }
        model.dxCall = word.uppercased()
    }

    // MARK: RadioObserver

    override func radioDidUpdateTransmit(_ radio: Radio) {
        if sending != nil, !radio.transmitRequested { transmitEnded() }
    }

    override func radioDidUpdateMode(_ radio: Radio) {
        decoder?.configure(settings, mode: radio.mode ?? Self.radioMode)
        updateTones()
    }

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected { tuningView?.clear() }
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
        UserDefaults.standard.set(["baud": s.baud, "shift": s.shift, "reverse": s.reverse, "usos": s.unshiftOnSpace], forKey: defaultsKey)
    }
}
