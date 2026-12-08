import UIKit
import ShackCore
import X6100Kit

/// SSTV in the footer, as the Mac's SSTVTXBarViewController: the TX mode,
/// the other station's call (for the {CALL} placeholder of the TX picture;
/// no RST field here, 2026-12-04: {RST} is the session's report), the level
/// (shared with the other digital apps), the time on the air, TX ("TX ON"
/// while sending, as the other footers).
///
/// XIB: SSTVTXBarViewController.xib (File's Owner: SSTVTXBarViewController)
///   - modeButton: UIButton (menu filled in code: the 7 TX modes)
///   - bandButton: "SSTV Freq", right of TX and styled as it (menu filled
///     in code: the SSTV frequencies, SSTVFrequencies, the one the dial is
///     on ticked); choosing one only tunes (the app keeps LSB-D / USB-D)
///   - callField: UITextField → callEdited: (Editing Changed): DX call, {CALL}
///   - levelSlider → levelChanged:, levelLabel: "−10 dB"
///   - infoLabel: size and time on the air; while sending the time left and
///     ALC; why TX did not start
///   - txButton → toggleTransmit:: sends the TX picture, or stops; red while
///     the radio is transmitting
@MainActor
final class SSTVTXBarViewController: UIViewController, RadioObserver, UITextFieldDelegate {
    @IBOutlet private var modeButton: UIButton?
    @IBOutlet private var bandButton: UIButton?
    @IBOutlet private var callField: UITextField?
    @IBOutlet private var levelSlider: UISlider?
    @IBOutlet private var levelLabel: UILabel?
    @IBOutlet private var infoLabel: UILabel?
    @IBOutlet private var txButton: UIButton?

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }
    private weak var panel: SSTVContextViewController?
    private var timer: Timer?
    private var messageUntil = 0.0
    private var dxObserver: NSObjectProtocol?

    init(panel: SSTVContextViewController) {
        self.panel = panel
        super.init(nibName: "SSTVTXBarViewController", bundle: nil)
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
        updateModeButton()
        if let f = callField {
            f.placeholder = "DX call"
            f.text = model.dxCall
            f.autocapitalizationType = .allCharacters
            f.autocorrectionType = .no
            f.spellCheckingType = .no
            f.returnKeyType = .done
            f.delegate = self
            KeyboardEchoBar.attach(to: f)               // the keyboard covers the footer
        }
        callField?.clearButtonMode = .whileEditing
        if let s = levelSlider {
            s.minimumValue = Float(AppModel.digitalLevelRange.lowerBound)
            s.maximumValue = Float(AppModel.digitalLevelRange.upperBound)
            s.isContinuous = true
            s.value = Float(model.digitalLevelDB)
        }
        updateLevel()
        dxObserver = NotificationCenter.default.addObserver(forName: AppModel.dxCallChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let f = self.callField, f.text != self.model.dxCall else { return }
                f.text = self.model.dxCall
            }
        }
        panel?.onTXState = { [weak self] in self?.updateTransmit() }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateLevel()
                self?.updateInfo()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        radio.addObserver(self)
        updateTransmit()
    }

    // MARK: Actions

    private func updateModeButton() {
        guard let b = modeButton else { return }
        let current = panel?.txMode ?? SSTVMode.transmit[4]
        b.menu = UIMenu(title: "TX mode", children: SSTVMode.transmit.map { m in
            UIAction(title: m.name, subtitle: "\(m.width) × \(m.height), \(Self.time(SSTVEncoder.seconds(m)))",
                     state: m == current ? .on : .off) { [weak self] _ in
                self?.panel?.txMode = m
                self?.updateModeButton()
                self?.updateTransmit()
            }
        })
        b.showsMenuAsPrimaryAction = true
        if var c = b.configuration {
            c.title = current.name
            b.configuration = c
        } else {
            b.setTitle(current.name, for: .normal)
        }
    }

    /// Typing in the DX field updates the call at once (upper case).
    @IBAction func callEdited(_ sender: UITextField) {
        let upper = (sender.text ?? "").uppercased()
        if upper != sender.text { sender.text = upper }
        model.dxCall = upper.trimmingCharacters(in: .whitespaces)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func textFieldShouldClear(_ textField: UITextField) -> Bool {
        if textField === callField { model.dxCall = "" }
        return true
    }

    @IBAction func levelChanged(_ sender: UISlider) {
        model.digitalLevelDB = Double(sender.value).rounded()
        updateLevel()
    }

    @IBAction func toggleTransmit(_ sender: Any) {
        if radio.transmitRequested {
            panel?.sstv.halt()
        } else if let panel, let problem = panel.transmit() {
            show(problem)
        }
        updateTransmit()
    }

    // MARK: Display

    private static func time(_ s: Double) -> String {
        let n = max(Int(s.rounded()), 0)
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    private func updateLevel() {
        if levelSlider?.isTracking != true { levelSlider?.value = Float(model.digitalLevelDB) }
        let db = Int(model.digitalLevelDB.rounded())
        levelLabel?.text = db < 0 ? "−\(-db) dB" : "0 dB"
    }

    private func show(_ message: String) {
        messageUntil = CACurrentMediaTime() + 6
        infoLabel?.textColor = .systemOrange
        infoLabel?.text = message
    }

    private func updateTransmit() {
        let mine = radio.transmitRequested && radio.transmitSource == .audio
        let onAir = radio.isTransmitting
        if let b = txButton {
            b.configuration = .footer(mine ? "TX ON" : "TX", color: onAir || mine ? .systemRed : nil)
            b.isEnabled = mine || (radio.canTransmit && !radio.transmitRequested && panel?.hasPicture == true)
        }
        modeButton?.isEnabled = !radio.transmitRequested
        updateBandButton()
        updateInfo()
    }

    /// Size and time on the air; while sending the time left and ALC; a
    /// message.
    private func updateInfo() {
        guard let label = infoLabel else { return }
        let mode = panel?.txMode ?? SSTVMode.transmit[4]
        if radio.transmitRequested, radio.transmitSource == .audio, let elapsed = radio.transmitElapsed {
            var alc = ""
            if let m = radio.txMeter { alc = String(format: "   ALC %.1f", m.alc) }
            label.textColor = .label
            label.text = "Sending \(mode.name): \(Self.time(SSTVEncoder.seconds(mode) - elapsed)) left\(alc)"
        } else if CACurrentMediaTime() >= messageUntil {
            if radio.state.isConnected, !radio.hasFirmwareExtensions {
                label.textColor = .secondaryLabel
                label.text = "Transmitting needs the 1KO125 firmware"
            } else {
                label.textColor = .secondaryLabel
                label.text = "\(mode.width) × \(mode.height), \(Self.time(SSTVEncoder.seconds(mode))) on the air"
            }
        }
    }

    // MARK: Frequencies

    private func updateBandButton() {
        guard let b = bandButton else { return }
        let here = SSTVFrequencies.entry(at: radio.frequency)
        b.menu = UIMenu(children: SSTVFrequencies.all.map { e in
            UIAction(title: e.title, state: e == here ? .on : .off) { [weak self] _ in
                self?.radio.setFrequency(e.hz)                 // the app keeps LSB-D / USB-D
            }
        })
        b.showsMenuAsPrimaryAction = true
        b.isEnabled = radio.state.isConnected && !radio.transmitRequested
    }

    // MARK: RadioObserver

    func radioDidUpdateFrequency(_ radio: Radio) { updateBandButton() }

    func radio(_ radio: Radio, didChangeState state: TransportState) { updateTransmit() }
    func radioDidUpdateTransmit(_ radio: Radio) { updateTransmit() }
    func radioDidUpdateMode(_ radio: Radio) { updateTransmit() }
    func radioDidCheckFirmware(_ radio: Radio) { updateTransmit() }
    func radio(_ radio: Radio, transmitDidStop reason: String) {
        updateTransmit()
        show(reason)
    }
}
