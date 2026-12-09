import UIKit
import ShackCore
import X6100Kit

/// App area of CW (receive only, as the Mac's): the views of ShackCore's
/// CWSession, under the full scope as in PHONE. Left: the decoded text
/// (double-tap a callsign to make it the DX), with Clear, the measured speed
/// and tone, and the decoder's threshold under it; right: the audio zoom
/// around the pitch (tap a signal to bring it onto the pitch, drag sideways
/// to move by 10 Hz steps).
///
/// Opening it puts the radio in CW (CW-R stays CW-R) with 500 Hz on the
/// pitch; closing it gives the radio back.
///
/// XIB: CWContextViewController.xib (File's Owner: CWContextViewController)
///   - textView:        UITextView, not editable
///   - clearButton → clearText:
///   - statusLabel:     UILabel ("24 WPM · 712 Hz")
///   - thresholdLabel:  UILabel ("Threshold 8 dB")
///   - thresholdSlider: UISlider → thresholdChanged:
///   - tuningView:      UIView, class CWTuningView
/// All outlets are optional.
@MainActor
final class CWContextViewController: UIViewController, AppPanel {
    @IBOutlet private var textView: UITextView?
    @IBOutlet private var clearButton: UIButton?
    @IBOutlet private var statusLabel: UILabel?
    @IBOutlet private var thresholdLabel: UILabel?
    @IBOutlet private var thresholdSlider: UISlider?
    @IBOutlet private var tuningView: CWTuningView?

    private var model: AppModel { .shared }

    /// The app itself (decoding, tuning).
    let cw = CWSession()
    private var closed = false

    /// 15 points on the iPad, 13 on the iPhone (Pocket).
    static let textFont = UIFont.monospacedSystemFont(ofSize: UIDevice.current.userInterfaceIdiom == .phone ? 13 : 15,
                                                      weight: .regular)

    var scopePanel: UIViewController? { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        if let tv = textView {
            tv.font = Self.textFont
            tv.textColor = .white
            tv.backgroundColor = UIColor(white: 0.08, alpha: 1)
            tv.layer.cornerRadius = 6
            tv.isEditable = false
            tv.isSelectable = false
            tv.textContainerInset = UIEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
            tv.text = CWSession.savedText
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(textDoubleTapped(_:)))
            doubleTap.numberOfTapsRequired = 2
            tv.addGestureRecognizer(doubleTap)
        }
        if let s = thresholdSlider {
            s.minimumValue = CWSession.thresholdRange.lowerBound
            s.maximumValue = CWSession.thresholdRange.upperBound
            s.isContinuous = true
            s.value = cw.threshold
        }
        updateThresholdLabel()
        statusLabel?.text = "No signal"

        tuningView?.onTune = { [weak self] hz in self?.cw.centre(onAudio: hz) }
        tuningView?.onNudge = { [weak self] hz in self?.cw.moveDial(by: hz) }
        cw.onText = { [weak self] text in self?.append(text) }
        cw.onSpectrum = { [weak self] s in self?.tuningView?.add(spectrum: s) }
        cw.onPitch = { [weak self] pitch, fl, fh, low, high in
            self?.tuningView?.setPitch(pitch, filterLow: fl, filterHigh: fh, low: low, high: high)
        }
        cw.onStatus = { [weak self] status, tone in
            self?.statusLabel?.text = status
            self?.tuningView?.setTone(tone)
        }
        cw.onDisconnect = { [weak self] in self?.tuningView?.clear() }
        cw.spectrumVisible = { [weak self] in self?.view.window != nil }
        cw.start()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        scrollToEnd()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let w = tuningView?.bounds.width, w > 0 { cw.spectrumColumns = Int(w) }
    }

    func appWillClose() {
        guard !closed else { return }
        closed = true
        cw.stop()
    }

    // MARK: Text

    private func append(_ text: String) {
        guard !closed, let tv = textView else { return }
        let atBottom = tv.contentOffset.y >= tv.contentSize.height - tv.bounds.height - 30
        let storage = tv.textStorage
        storage.beginEditing()
        storage.append(NSAttributedString(string: text, attributes: [.font: Self.textFont,
                                                                     .foregroundColor: UIColor.white]))
        if storage.length > CWSession.maxText {
            storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - CWSession.maxText))
        }
        storage.endEditing()
        if atBottom { scrollToEnd() }
    }

    private func scrollToEnd() {
        guard let tv = textView, tv.textStorage.length > 0 else { return }
        tv.scrollRangeToVisible(NSRange(location: tv.textStorage.length - 1, length: 1))
    }

    @IBAction func clearText(_ sender: Any) {
        textView?.text = ""
        cw.clearText()
    }

    /// Double-tap on a callsign in the text: it becomes the DX.
    @objc private func textDoubleTapped(_ g: UITapGestureRecognizer) {
        guard let tv = textView, tv.textStorage.length > 0 else { return }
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

    // MARK: Threshold

    @IBAction func thresholdChanged(_ sender: UISlider) {
        cw.setThreshold(sender.value)
        updateThresholdLabel()
    }

    private func updateThresholdLabel() {
        thresholdLabel?.text = String(format: "Threshold %.0f dB", cw.threshold)
    }
}
