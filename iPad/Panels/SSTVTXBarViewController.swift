import UIKit
import ShackCore
import X6100Kit

/// SSTV in the footer, left to right (2026-12-11): SSTV Freq, the TX mode,
/// the level (shared with the other digital apps), TX ("TX ON" while
/// sending, as the other footers). The DX call is over the TX canvas (the
/// panel); why TX did not start or stopped is shown on the RX canvas.
///
/// XIB: SSTVTXBarViewController.xib (File's Owner: SSTVTXBarViewController)
///   - bandButton: "SSTV Freq", styled as TX (menu filled in code: the SSTV
///     frequencies, SSTVFrequencies, the one the dial is on ticked);
///     choosing one only tunes (the app keeps LSB-D / USB-D)
///   - modeButton: styled as TX (menu filled in code: the 7 TX modes, with
///     their size and time on the air)
///   - levelSlider → levelChanged:, levelLabel: "−10 dB"
///   - txButton → toggleTransmit:: sends the TX picture, or stops; red while
///     the radio is transmitting
@MainActor
final class SSTVTXBarViewController: UIViewController, RadioObserver {
    @IBOutlet private var modeButton: UIButton?
    @IBOutlet private var bandButton: UIButton?
    @IBOutlet private var levelSlider: UISlider?
    @IBOutlet private var levelLabel: UILabel?
    @IBOutlet private var txButton: UIButton?

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }
    private weak var panel: SSTVContextViewController?
    private var timer: Timer?

    init(panel: SSTVContextViewController) {
        self.panel = panel
        super.init(nibName: "SSTVTXBarViewController", bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Created in code")
    }

    deinit {
        timer?.invalidate()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        updateModeButton()
        if let s = levelSlider {
            s.minimumValue = Float(AppModel.digitalLevelRange.lowerBound)
            s.maximumValue = Float(AppModel.digitalLevelRange.upperBound)
            s.isContinuous = true
            s.value = Float(model.digitalLevelDB)
        }
        updateLevel()
        panel?.onTXState = { [weak self] in self?.updateTransmit() }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLevel() }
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
        b.configuration = .footer(current.name)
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

    /// Why TX did not start or stopped: on the RX canvas (the panel).
    private func show(_ message: String) {
        panel?.showMessage(message)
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
