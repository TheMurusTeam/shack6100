import AppKit
import ShackCore
import X6100Kit

/// TX bar of FT8/FT4/FT2, shown in the footer. The QSO is run by the FTx
/// panel (FTxContextViewController); this bar starts and stops it.
///
/// XIB: FTxTXBarViewController.xib (about 624 × 48)
///   - cqButton:     NSButton (Push) → callCQ(_:): call CQ from the next slot
///   - enableButton: NSButton, Type "Push On Push Off", title "Enable TX"
///                   → toggleEnable(_:): transmit when our slot comes;
///                   red while on the air
///   - haltButton:   NSButton (Push) → halt(_:): off the air now
///   - levelSlider:  NSSlider, continuous, −60…0 dB → levelChanged(_:):
///                   the audio level (AF power), shared with RTTY; lowered
///                   by itself when the radio's ALC goes up
///   - levelLabel:   NSTextField (Label), optional: "−10 dB"
///   - infoLabel:    NSTextField (Label): what goes out next, or a message
final class FTxTXBarViewController: PanelViewController {
    @IBOutlet weak var cqButton: NSButton?
    @IBOutlet weak var enableButton: NSButton?
    @IBOutlet weak var haltButton: NSButton?
    @IBOutlet weak var levelSlider: NSSlider?
    @IBOutlet weak var levelLabel: NSTextField?
    @IBOutlet weak var infoLabel: NSTextField?

    private weak var panel: FTxContextViewController?
    private var observer: NSObjectProtocol?
    private var messageUntil = 0.0

    init(panel: FTxContextViewController) {
        self.panel = panel
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("Panels are created in code and load their own XIB")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        cqButton?.toolTip = "Call CQ from the next slot"
        enableButton?.toolTip = "Transmit when our slot comes (double-click a message to answer it)"
        haltButton?.toolTip = "Off the air now"
        if let slider = levelSlider {
            slider.minValue = AppModel.digitalLevelRange.lowerBound
            slider.maxValue = AppModel.digitalLevelRange.upperBound
            slider.isContinuous = true
            slider.toolTip = "Transmit audio level (AF power): lowered by itself if the radio's ALC goes up"
        }
        observer = NotificationCenter.default.addObserver(forName: FTxContextViewController.transmitStateChanged,
                                                          object: nil, queue: .main) { [weak self] n in
            let text = n.userInfo?["info"] as? String
            MainActor.assumeIsolated {
                if let text { self?.show(text) }
                self?.update()
            }
        }
        update()
    }

    override func panelWillClose() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    // MARK: Actions

    @IBAction func callCQ(_ sender: Any?) {
        panel?.callCQ()
    }

    @IBAction func toggleEnable(_ sender: NSButton) {
        guard let panel else { return }
        if sender.state == .on, !panel.canEnableTX {
            show("Double-click a message to answer it, or call CQ")
            NSSound.beep()
        }
        panel.setTXEnabled(sender.state == .on)
        update()
    }

    @IBAction func halt(_ sender: Any?) {
        panel?.halt()
    }

    @IBAction func levelChanged(_ sender: NSSlider) {
        model.digitalLevelDB = sender.doubleValue.rounded()
        updateLevel()
    }

    // MARK: Display

    private func updateLevel() {
        levelSlider?.doubleValue = model.digitalLevelDB
        let db = Int(model.digitalLevelDB.rounded())
        levelLabel?.stringValue = db < 0 ? "−\(-db) dB" : "0 dB"
    }

    private func show(_ message: String) {
        messageUntil = CACurrentMediaTime() + 4
        infoLabel?.textColor = .systemOrange
        infoLabel?.stringValue = message
    }

    private func update() {
        guard let panel else { return }
        enableButton?.state = panel.txEnabled ? .on : .off
        let onAir = panel.isTransmittingNow && radio.isTransmitting
        enableButton?.bezelColor = onAir ? .systemRed : nil
        enableButton?.contentTintColor = onAir ? .white : nil
        let connected = radio.state.isConnected
        // CQ and Enable TX only with the 1KO125 extensions (see FirmwareCheck).
        let canTX = connected && radio.hasFirmwareExtensions
        cqButton?.isEnabled = canTX
        enableButton?.isEnabled = canTX
        haltButton?.isEnabled = connected
        let note = FirmwareCheck.transmitNote(radio)
        cqButton?.toolTip = note ?? "Call CQ from the next slot"
        enableButton?.toolTip = note ?? "Transmit when our slot comes (double-click a message to answer it)"
        updateLevel()
        if CACurrentMediaTime() >= messageUntil {
            infoLabel?.textColor = panel.isTransmittingNow ? .systemRed : .labelColor
            infoLabel?.stringValue = panel.statusText
        }
    }

    // MARK: RadioObserver

    override func radio(_ radio: Radio, didChangeState state: TransportState) { update() }
    override func radioDidUpdateTransmit(_ radio: Radio) { update() }
}
