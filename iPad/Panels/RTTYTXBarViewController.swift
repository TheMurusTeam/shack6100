import UIKit
import ShackCore
import X6100Kit

/// TX bar of RTTY in the footer, as the Mac's RTTYTXBarViewController. The
/// text to send is in the RTTY panel's TX box; this bar sends it.
///
/// XIB: RTTYTXBarViewController.xib (File's Owner: RTTYTXBarViewController)
///   - macroButton: UIButton (menu filled in code): a macro into the TX text;
///     styled as TX (UIButton.Configuration.footer)
///   - dxField: UITextField → dxEdited: (Editing Changed): the other
///     station's callsign (<CALL>)
///   - levelSlider → levelChanged:: the audio level, −60…0 dB, shared with
///     the other digital apps
///   - levelLabel: "−10 dB"
///   - infoLabel: time on the air, or why the text cannot be sent
///   - txButton → toggleTransmit:: sends the TX text, or stops; red while
///     the radio is transmitting
@MainActor
final class RTTYTXBarViewController: UIViewController, RadioObserver, UITextFieldDelegate {
    @IBOutlet private var macroButton: UIButton?
    @IBOutlet private var dxField: UITextField?
    @IBOutlet private var levelSlider: UISlider?
    @IBOutlet private var levelLabel: UILabel?
    @IBOutlet private var infoLabel: UILabel?
    @IBOutlet private var txButton: UIButton?

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }
    private weak var panel: RTTYContextViewController?
    private var timer: Timer?
    private var messageUntil = 0.0
    private var dxObserver: NSObjectProtocol?

    init(panel: RTTYContextViewController) {
        self.panel = panel
        super.init(nibName: "RTTYTXBarViewController", bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Created in code")
    }

    deinit {
        timer?.invalidate()
        if let dxObserver { NotificationCenter.default.removeObserver(dxObserver) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        if let b = macroButton {
            b.configuration = .footer("Macros")     // as TX
            b.menu = UIMenu(children: KeyboardMacro.rttyDefaults.map { m in
                UIAction(title: m.name, subtitle: m.text) { [weak self] _ in self?.panel?.insertMacro(m) }
            })
            b.showsMenuAsPrimaryAction = true
        }
        if let f = dxField {
            f.placeholder = "DX call"
            f.text = model.dxCall
            f.autocapitalizationType = .allCharacters
            f.autocorrectionType = .no
            f.spellCheckingType = .no
            f.clearButtonMode = .whileEditing
            f.returnKeyType = .done
            f.delegate = self
            KeyboardEchoBar.attach(to: f)               // the keyboard covers the footer
        }
        if let s = levelSlider {
            s.minimumValue = Float(AppModel.digitalLevelRange.lowerBound)
            s.maximumValue = Float(AppModel.digitalLevelRange.upperBound)
            s.isContinuous = true
            s.value = Float(model.digitalLevelDB)
        }
        updateLevelLabel()
        dxObserver = NotificationCenter.default.addObserver(forName: AppModel.dxCallChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let f = self.dxField, f.text != self.model.dxCall else { return }
                f.text = self.model.dxCall
            }
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateInfo() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        radio.addObserver(self)
        updateTransmit()
    }

    // MARK: Actions

    /// Typing in the DX field updates the call at once (upper case).
    @IBAction func dxEdited(_ sender: UITextField) {
        let upper = (sender.text ?? "").uppercased()
        if upper != sender.text { sender.text = upper }
        model.dxCall = upper.trimmingCharacters(in: .whitespaces)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func textFieldShouldClear(_ textField: UITextField) -> Bool {
        model.dxCall = ""
        return true
    }

    @IBAction func levelChanged(_ sender: UISlider) {
        model.digitalLevelDB = Double(sender.value).rounded()
        updateLevelLabel()
    }

    @IBAction func toggleTransmit(_ sender: Any) {
        if radio.transmitRequested {
            radio.stopTransmit()
        } else if let panel, let problem = panel.transmit(amplitude: model.transmitAmplitude()) {
            show(problem)
        }
        updateTransmit()
    }

    // MARK: Display

    private func updateLevelLabel() {
        let db = Int(model.digitalLevelDB.rounded())
        levelLabel?.text = db < 0 ? "−\(-db) dB" : "0 dB"
    }

    private func show(_ message: String) {
        messageUntil = CACurrentMediaTime() + 4
        infoLabel?.textColor = .systemOrange
        infoLabel?.text = message
    }

    private func updateTransmit() {
        let mine = radio.transmitRequested && radio.transmitSource == .audio
        let onAir = radio.isTransmitting
        if let b = txButton {
            b.configuration = .footer(mine ? "TX ON" : "TX", color: onAir || mine ? .systemRed : nil)
            b.isEnabled = mine || (radio.canTransmit && !radio.transmitRequested)
        }
        updateInfo()
    }

    /// Time on the air (elapsed / length of the message), or a message.
    private func updateInfo() {
        guard let label = infoLabel else { return }
        if radio.transmitSource == .audio, let elapsed = radio.transmitElapsed {
            let total = Int((radio.transmitDuration ?? 0).rounded())
            let s = Int(elapsed)
            label.textColor = .label
            label.text = String(format: "%d:%02d / %d:%02d", s / 60, s % 60, total / 60, total % 60)
        } else if CACurrentMediaTime() >= messageUntil {
            if radio.state.isConnected, !radio.hasFirmwareExtensions {
                label.textColor = .secondaryLabel
                label.text = "Transmitting needs the 1KO125 firmware"
            } else {
                label.text = ""
            }
        }
    }

    // MARK: RadioObserver

    func radio(_ radio: Radio, didChangeState state: TransportState) { updateTransmit() }
    func radioDidUpdateTransmit(_ radio: Radio) { updateTransmit() }
    func radioDidUpdateMode(_ radio: Radio) { updateTransmit() }
    func radioDidCheckFirmware(_ radio: Radio) { updateTransmit() }
    func radio(_ radio: Radio, transmitDidStop reason: String) {
        updateTransmit()
        show(reason)
    }
}
