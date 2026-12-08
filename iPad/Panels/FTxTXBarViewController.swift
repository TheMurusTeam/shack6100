import UIKit
import ShackCore
import X6100Kit

/// TX bar of FT8/FT4/FT2 in the footer, as the Mac's FTxTXBarViewController.
/// The QSO is run by the FTx panel (FTxContextViewController); this bar
/// starts and stops it.
///
/// XIB: FTxTXBarViewController.xib (File's Owner: FTxTXBarViewController)
///   - cqButton → callCQ:: call CQ from the next slot
///   - enableButton → toggleEnable:: transmit when our slot comes; red
///     while on the air
///   - haltButton → halt:: off the air now
///   - levelSlider → levelChanged:: the audio level (AF power), −60…0 dB,
///     shared with the other digital apps; lowered by itself when the
///     radio's ALC goes up
///   - levelLabel: "−10 dB"
///   - infoLabel: what goes out next, or a message
@MainActor
final class FTxTXBarViewController: UIViewController, RadioObserver {
    @IBOutlet private var cqButton: UIButton?
    @IBOutlet private var enableButton: UIButton?
    @IBOutlet private var haltButton: UIButton?
    @IBOutlet private var levelSlider: UISlider?
    @IBOutlet private var levelLabel: UILabel?
    @IBOutlet private var infoLabel: UILabel?

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }
    private weak var panel: FTxContextViewController?
    private var observer: NSObjectProtocol?
    private var messageUntil = 0.0

    /// `nibName`: the iPad's XIB, or the iPhone's (Pocket, PocketFTxTXBar).
    init(panel: FTxContextViewController, nibName: String = "FTxTXBarViewController") {
        self.panel = panel
        super.init(nibName: nibName, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Created in code")
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        if let s = levelSlider {
            s.minimumValue = Float(AppModel.digitalLevelRange.lowerBound)
            s.maximumValue = Float(AppModel.digitalLevelRange.upperBound)
            s.isContinuous = true
        }
        observer = NotificationCenter.default.addObserver(forName: FTxSession.stateChanged, object: nil,
                                                          queue: .main) { [weak self] n in
            let text = n.userInfo?["info"] as? String
            MainActor.assumeIsolated {
                if let text { self?.show(text) }
                self?.update()
            }
        }
        radio.addObserver(self)
        update()
    }

    // MARK: Actions

    @IBAction func callCQ(_ sender: Any) {
        panel?.callCQ()
    }

    @IBAction func toggleEnable(_ sender: Any) {
        guard let panel else { return }
        let on = !panel.txEnabled
        if on, !panel.canEnableTX {
            show("Double-tap a message to answer it, or call CQ")
        }
        panel.setTXEnabled(on)
        update()
    }

    @IBAction func halt(_ sender: Any) {
        panel?.halt()
    }

    @IBAction func levelChanged(_ sender: UISlider) {
        model.digitalLevelDB = Double(sender.value).rounded()
        updateLevel()
    }

    // MARK: Display

    private func updateLevel() {
        levelSlider?.value = Float(model.digitalLevelDB)
        let db = Int(model.digitalLevelDB.rounded())
        levelLabel?.text = db < 0 ? "−\(-db) dB" : "0 dB"
    }

    private func show(_ message: String) {
        messageUntil = CACurrentMediaTime() + 4
        infoLabel?.textColor = .systemOrange
        infoLabel?.text = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.1) { [weak self] in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    /// As the TX button of the other footers (PHONE, RTTY, SSTV): filled,
    /// grey when idle, white bold title, large corners.
    private func style(_ b: UIButton?, _ title: String, color: UIColor?) {
        guard let b else { return }
        var c = UIButton.Configuration.footer(title, color: color)
        // iPhone: three buttons in a row; a smaller title on one line, so
        // "Enable TX" does not wrap.
        if UIDevice.current.userInterfaceIdiom == .phone {
            c.titleLineBreakMode = .byClipping
            c.contentInsets.leading = 4
            c.contentInsets.trailing = 4
            c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
                var a = a
                a.font = .systemFont(ofSize: 16, weight: .bold)
                return a
            }
        }
        b.configuration = c
    }

    private func update() {
        guard let panel else { return }
        let onAir = panel.isTransmittingNow && radio.isTransmitting
        style(cqButton, "CQ", color: nil)
        style(haltButton, "Halt", color: onAir ? .systemRed : nil)
        style(enableButton, "Enable TX", color: onAir ? .systemRed : (panel.txEnabled ? .systemBlue : nil))
        let connected = radio.state.isConnected
        // CQ and Enable TX only with the 1KO125 extensions.
        let canTX = connected && radio.hasFirmwareExtensions
        cqButton?.isEnabled = canTX
        enableButton?.isEnabled = canTX
        haltButton?.isEnabled = connected
        updateLevel()
        if CACurrentMediaTime() >= messageUntil {
            if connected, !radio.hasFirmwareExtensions {
                infoLabel?.textColor = .secondaryLabel
                infoLabel?.text = "Transmitting needs the 1KO125 firmware"
            } else {
                infoLabel?.textColor = panel.isTransmittingNow ? .systemRed : .label
                infoLabel?.text = panel.statusText
            }
        }
    }

    // MARK: RadioObserver

    func radio(_ radio: Radio, didChangeState state: TransportState) { update() }
    func radioDidUpdateTransmit(_ radio: Radio) { update() }
    func radioDidCheckFirmware(_ radio: Radio) { update() }
}
