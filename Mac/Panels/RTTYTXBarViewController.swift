import AppKit
import ShackCore
import X6100Kit

/// TX bar of RTTY, shown in the footer. The text to send is in the RTTY
/// panel's TX box; this bar sends it.
///
/// XIB: RTTYTXBarViewController.xib (about 624 × 48)
///   - macroPopup:    NSPopUpButton, Type "Pull Down" → macroChosen(_:);
///                    items filled in code (the first one is the title)
///   - dxField:       NSTextField: the other station's callsign (<CALL>)
///                    → dxEntered(_:)
///   - dxClearButton: NSButton → clearDX(_:), optional
///   - levelSlider:   NSSlider, continuous, −60…0 dB → levelChanged(_:)
///   - levelLabel:    NSTextField (Label), optional: "−10 dB"
///   - infoLabel:     NSTextField (Label): time on the air, or why the
///                    text cannot be sent
///   - txButton:      NSButton, Type "Push On Push Off", title TX
///                    → toggleTransmit(_:): sends the TX text, or stops;
///                    red while the radio is transmitting
final class RTTYTXBarViewController: PanelViewController, NSTextFieldDelegate {
    @IBOutlet weak var macroPopup: NSPopUpButton?
    @IBOutlet weak var dxField: NSTextField?
    @IBOutlet weak var dxClearButton: NSButton?
    @IBOutlet weak var levelSlider: NSSlider?
    @IBOutlet weak var levelLabel: NSTextField?
    @IBOutlet weak var infoLabel: NSTextField?
    @IBOutlet weak var txButton: NSButton?

    private weak var panel: RTTYContextViewController?
    private var timer: Timer?
    private var messageUntil = 0.0
    private var dxObserver: NSObjectProtocol?

    init(panel: RTTYContextViewController) {
        self.panel = panel
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("Panels are created in code and load their own XIB")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let p = macroPopup {
            p.pullsDown = true
            p.removeAllItems()
            p.addItem(withTitle: "Macros")
            for (i, m) in KeyboardMacro.rttyDefaults.enumerated() {
                p.addItem(withTitle: m.name)
                p.lastItem?.tag = i
                p.lastItem?.toolTip = m.text
            }
        }
        dxField?.delegate = self
        dxField?.placeholderString = "DX call"
        dxField?.stringValue = model.dxCall
        dxClearButton?.toolTip = "Clear the DX call"
        if let slider = levelSlider {
            slider.minValue = AppModel.digitalLevelRange.lowerBound
            slider.maxValue = AppModel.digitalLevelRange.upperBound
            slider.isContinuous = true
            slider.doubleValue = model.digitalLevelDB
            slider.toolTip = "Transmit audio level: lower it if the radio's ALC is high"
        }
        updateLevelLabel()
        dxObserver = NotificationCenter.default.addObserver(forName: AppModel.dxCallChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let f = self.dxField, f.stringValue != self.model.dxCall else { return }
                f.stringValue = self.model.dxCall
            }
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateInfo() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        updateTransmit()
    }

    override func panelWillClose() {
        timer?.invalidate()
        timer = nil
        if let dxObserver { NotificationCenter.default.removeObserver(dxObserver) }
        dxObserver = nil
    }

    // MARK: Actions

    @IBAction func macroChosen(_ sender: NSPopUpButton) {
        let i = sender.selectedTag()
        guard sender.indexOfSelectedItem > 0, KeyboardMacro.rttyDefaults.indices.contains(i) else { return }
        panel?.insertMacro(KeyboardMacro.rttyDefaults[i])
    }

    @IBAction func dxEntered(_ sender: NSTextField) {
        model.dxCall = sender.stringValue.trimmingCharacters(in: .whitespaces).uppercased()
        sender.stringValue = model.dxCall
    }

    /// Typing in the DX field updates the call at once (upper case).
    func controlTextDidChange(_ obj: Notification) {
        guard let f = dxField, (obj.object as? NSTextField) === f else { return }
        let upper = f.stringValue.uppercased()
        if upper != f.stringValue { f.stringValue = upper }
        model.dxCall = upper.trimmingCharacters(in: .whitespaces)
    }

    @IBAction func clearDX(_ sender: Any?) {
        model.dxCall = ""
        dxField?.stringValue = ""
    }

    @IBAction func levelChanged(_ sender: NSSlider) {
        model.digitalLevelDB = sender.doubleValue.rounded()
        updateLevelLabel()
    }

    @IBAction func toggleTransmit(_ sender: NSButton) {
        if radio.transmitRequested {
            radio.stopTransmit()
        } else if let panel, let problem = panel.transmit(amplitude: model.transmitAmplitude()) {
            show(problem)
            NSSound.beep()
        }
        updateTransmit()
    }

    // MARK: Display

    private func updateLevelLabel() {
        let db = Int(model.digitalLevelDB.rounded())
        levelLabel?.stringValue = db < 0 ? "−\(-db) dB" : "0 dB"
    }

    private func show(_ message: String) {
        messageUntil = CACurrentMediaTime() + 4
        infoLabel?.textColor = .systemOrange
        infoLabel?.stringValue = message
    }

    private func updateTransmit() {
        let mine = radio.transmitRequested && radio.transmitSource == .audio
        txButton?.state = mine ? .on : .off
        txButton?.isEnabled = mine || (radio.canTransmit && !radio.transmitRequested)
        txButton?.toolTip = FirmwareCheck.transmitNote(radio)
        let onAir = radio.isTransmitting
        txButton?.bezelColor = onAir ? .systemRed : nil
        txButton?.contentTintColor = onAir ? .white : nil
        updateInfo()
    }

    /// Time on the air (elapsed / length of the message), or a message.
    private func updateInfo() {
        guard let label = infoLabel else { return }
        if radio.transmitSource == .audio, let elapsed = radio.transmitElapsed {
            let total = Int((radio.transmitDuration ?? 0).rounded())
            let s = Int(elapsed)
            label.textColor = .labelColor
            label.stringValue = String(format: "%d:%02d / %d:%02d", s / 60, s % 60, total / 60, total % 60)
        } else if CACurrentMediaTime() >= messageUntil {
            label.stringValue = ""
        }
    }

    // MARK: RadioObserver

    override func radio(_ radio: Radio, didChangeState state: TransportState) { updateTransmit() }
    override func radioDidUpdateTransmit(_ radio: Radio) { updateTransmit() }
    override func radioDidUpdateMode(_ radio: Radio) { updateTransmit() }
    override func radio(_ radio: Radio, transmitDidStop reason: String) {
        updateTransmit()
        show(reason)
    }
}
