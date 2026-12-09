import UIKit
import ShackCore
import X6100Kit

/// App area of RTTY, as the Mac's RTTYContextViewController: the views of
/// ShackCore's RTTYSession. Left: the tuning display (tap a signal to
/// centre it, drag sideways to move it) and the settings; right: the text
/// to send and the received text.
///
/// Transmitting is started from the RTTY TX bar in the footer
/// (RTTYTXBarViewController): it calls `transmit(amplitude:)`, and the
/// macros go into the TX text with `insertMacro(_:)`. What is sent is
/// echoed in the receive text in red, as it goes out; receiving pauses
/// meanwhile. Double-tap a callsign in the received text to put it in the
/// DX field.
///
/// XIB: RTTYContextViewController.xib (File's Owner: RTTYContextViewController)
///   - tuningView: RTTYTuningView
///   - presetButton, baudButton, shiftButton, polarityButton, usosButton:
///     UIButton (menus filled in code)
///   - txTextView: UITextView, the text to send
///   - rxTextView: UITextView, the received text (made read-only in code)
///   - clearButton → clearReceived:, optional
/// All outlets are optional.
@MainActor
final class RTTYContextViewController: UIViewController, AppPanel {
    @IBOutlet private var tuningView: RTTYTuningView?
    @IBOutlet private var presetButton: UIButton?
    @IBOutlet private var baudButton: UIButton?
    @IBOutlet private var shiftButton: UIButton?
    @IBOutlet private var polarityButton: UIButton?
    @IBOutlet private var usosButton: UIButton?
    @IBOutlet private var txTextView: UITextView?
    @IBOutlet private var rxTextView: UITextView?
    @IBOutlet private var clearButton: UIButton?

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// The app itself (decoding, transmitting).
    let rtty = RTTYSession()
    private var closed = false

    /// Received text kept (characters).
    private static let maxText = 50_000
    /// 15 points on the iPad; 11 on the iPhone (Pocket), so that more of a
    /// line fits the narrow screen before wrapping.
    static let textFont = UIFont.monospacedSystemFont(ofSize: UIDevice.current.userInterfaceIdiom == .phone ? 11 : 15,
                                                      weight: .regular)
    static let rxColor = UIColor.white
    /// Colour of the transmitted text in the receive window.
    static let echoColor = UIColor.systemRed

    /// The RX and TX text, kept while another app is shown, until quitting.
    private static var savedRX: NSAttributedString?
    private static var savedTX: String?

    var scopePanel: UIViewController? { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        for tv in [txTextView, rxTextView].compactMap({ $0 }) {
            tv.font = Self.textFont
            tv.backgroundColor = UIColor(white: 0.08, alpha: 1)
            tv.textColor = Self.rxColor
            tv.layer.cornerRadius = 6
            tv.autocorrectionType = .no
            tv.autocapitalizationType = .allCharacters
            tv.spellCheckingType = .no
            tv.smartQuotesType = .no
            tv.smartDashesType = .no
            tv.smartInsertDeleteType = .no
            tv.textContainerInset = UIEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
        }
        txTextView?.isEditable = true
        if let tx = txTextView {
            KeyboardEchoBar.attach(to: tx, title: "TX text")     // the keyboard covers the TX box
        }
        if let rx = rxTextView {
            rx.isEditable = false
            rx.isSelectable = false
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(rxDoubleTapped(_:)))
            doubleTap.numberOfTapsRequired = 2
            rx.addGestureRecognizer(doubleTap)
        }
        restoreText()

        tuningView?.onTune = { [weak self] hz in self?.rtty.centre(onAudio: hz) }
        tuningView?.onNudge = { [weak self] hz in self?.rtty.moveDial(by: hz) }
        rtty.onReceived = { [weak self] text in self?.append(text, color: Self.rxColor) }
        rtty.onEcho = { [weak self] text in self?.append(text, color: Self.echoColor) }
        rtty.onUnsent = { [weak self] unsent in
            guard let tv = self?.txTextView else { return }
            tv.text = unsent + (tv.text.isEmpty ? "" : "\n" + tv.text)
        }
        rtty.onLevels = { [weak self] t in self?.tuningView?.setLevels(t) }
        rtty.onSpectrum = { [weak self] s in self?.tuningView?.add(spectrum: s) }
        rtty.onTones = { [weak self] mark, space, low, high in
            guard let self else { return }
            let f = self.rtty.settings.filterEdges
            self.tuningView?.setFilter(low: Double(f.low), high: Double(f.high))
            self.tuningView?.setTones(mark: mark, space: space, low: low, high: high)
        }
        rtty.onState = { [weak self] in self?.updateSettings() }
        rtty.onDisconnect = { [weak self] in self?.tuningView?.clear() }
        rtty.spectrumVisible = { [weak self] in self?.view.window != nil }

        rtty.start()
        updateSettings()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let w = tuningView?.bounds.width, w > 0 { rtty.spectrumColumns = Int(w) }
    }

    func appWillClose() {
        guard !closed else { return }
        closed = true
        saveText()
        rtty.stop()
    }

    // MARK: Settings

    private static func baudText(_ b: Double) -> String {
        b == b.rounded() ? "\(Int(b)) bd" : "\(b) bd"
    }

    /// The settings menus, the current choice ticked; fixed while a
    /// message is on the air.
    private func updateSettings() {
        let s = rtty.settings
        let preset = rtty.presetIndex
        configure(presetButton, title: preset.map { RTTYPreset.all[$0].name } ?? "Custom",
                  items: RTTYPreset.all.enumerated().map { i, p -> MenuItem in
                      (p.name, i == preset, { [weak self] in self?.rtty.choosePreset(i) })
                  })
        configure(baudButton, title: Self.baudText(s.baud), items: RTTYSettings.baudRates.map { b -> MenuItem in
            (Self.baudText(b), b == s.baud, { [weak self] in self?.rtty.setBaud(b) })
        })
        configure(shiftButton, title: "\(Int(s.shift)) Hz", items: RTTYSettings.shifts.map { sh -> MenuItem in
            ("\(Int(sh)) Hz", sh == s.shift, { [weak self] in self?.rtty.setShift(sh) })
        })
        configure(polarityButton, title: s.reverse ? "Reverse" : "Normal", items: [
            ("Normal", !s.reverse, { [weak self] in self?.rtty.setReverse(false) }),
            ("Reverse", s.reverse, { [weak self] in self?.rtty.setReverse(true) }),
        ])
        configure(usosButton, title: s.unshiftOnSpace ? "USOS On" : "USOS Off", items: [
            ("USOS On", s.unshiftOnSpace, { [weak self] in self?.rtty.setUnshiftOnSpace(true) }),
            ("USOS Off (DWD)", !s.unshiftOnSpace, { [weak self] in self?.rtty.setUnshiftOnSpace(false) }),
        ])
        let free = !rtty.isSending
        for b in [presetButton, baudButton, shiftButton, polarityButton, usosButton] { b?.isEnabled = free }
    }

    typealias MenuItem = (title: String, on: Bool, action: () -> Void)

    private func configure(_ b: UIButton?, title: String, items: [MenuItem]) {
        guard let b else { return }
        b.menu = UIMenu(children: items.map { t, on, action in
            UIAction(title: t, state: on ? .on : .off) { _ in action() }
        })
        b.showsMenuAsPrimaryAction = true
        b.setStyledTitle(title)
    }

    @IBAction func clearReceived(_ sender: Any) {
        rxTextView?.attributedText = NSAttributedString()
        Self.savedRX = nil
    }

    // MARK: Text

    private func restoreText() {
        if let rx = Self.savedRX, let tv = rxTextView {
            tv.attributedText = rx
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.scrollToEnd() } }
        }
        if let tx = Self.savedTX { txTextView?.text = tx }
    }

    private func saveText() {
        if let rx = rxTextView?.attributedText { Self.savedRX = rx }
        Self.savedTX = txTextView?.text
    }

    private func scrollToEnd() {
        guard let tv = rxTextView else { return }
        tv.layoutIfNeeded()
        let bottom = max(tv.contentSize.height - tv.bounds.height + tv.adjustedContentInset.bottom, -tv.adjustedContentInset.top)
        tv.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
    }

    /// Appends to the receive text, following it unless scrolled up.
    private func append(_ text: String, color: UIColor) {
        guard !text.isEmpty, let tv = rxTextView else { return }
        let atBottom = tv.contentOffset.y + tv.bounds.height >= tv.contentSize.height - 40
        let storage = tv.textStorage
        storage.beginEditing()
        storage.append(NSAttributedString(string: text, attributes: [.font: Self.textFont, .foregroundColor: color]))
        if storage.length > Self.maxText {
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - Self.maxText))
        }
        storage.endEditing()
        if atBottom { scrollToEnd() }
    }

    /// Double-tap on a callsign in the received text: it becomes the DX.
    @objc private func rxDoubleTapped(_ g: UITapGestureRecognizer) {
        guard let tv = rxTextView, tv.textStorage.length > 0 else { return }
        var p = g.location(in: tv)
        p.x -= tv.textContainerInset.left
        p.y -= tv.textContainerInset.top
        let index = tv.layoutManager.characterIndex(for: p, in: tv.textContainer,
                                                    fractionOfDistanceBetweenInsertionPoints: nil)
        let s = tv.textStorage.string as NSString
        guard index < s.length else { return }
        // A word of letters, digits and "/" (portable prefixes and suffixes).
        let callChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/"))
        func isCall(_ i: Int) -> Bool {
            guard let u = UnicodeScalar(s.character(at: i)) else { return false }
            return callChars.contains(u)
        }
        guard isCall(index) else { return }
        var start = index, end = index + 1
        while start > 0, isCall(start - 1) { start -= 1 }
        while end < s.length, isCall(end) { end += 1 }
        let word = s.substring(with: NSRange(location: start, length: end - start))
        guard KeyboardMacro.looksLikeCallsign(word) else { return }
        model.dxCall = word.uppercased()
    }

    // MARK: For the TX bar

    /// Puts a macro's text in the TX text at the cursor (replacing the
    /// selection), with the placeholders that have a value filled in.
    func insertMacro(_ macro: KeyboardMacro) {
        guard let tv = txTextView else { return }
        var insert = rtty.expand(macro)
        let range = tv.selectedRange.location == NSNotFound
            ? NSRange(location: (tv.text as NSString).length, length: 0) : tv.selectedRange
        let s = tv.text as NSString
        // On a line of its own, after text already there.
        if range.location > 0, s.character(at: range.location - 1) != 10 { insert = "\n" + insert }
        tv.text = s.replacingCharacters(in: range, with: insert)
        tv.selectedRange = NSRange(location: range.location + (insert as NSString).length, length: 0)
    }

    /// Sends the TX text. Returns why it cannot, or nil once transmitting
    /// has started (the TX text is then emptied).
    func transmit(amplitude: Double) -> String? {
        guard let tv = txTextView else { return "No TX text" }
        if let problem = rtty.transmit(tv.text, amplitude: amplitude) { return problem }
        tv.text = ""
        tv.resignFirstResponder()
        return nil
    }
}
