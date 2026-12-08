import UIKit
import ShackCore
import X6100Kit

/// Popover: the radio's DSP, as the Mac's radio panel buttons. PRE, ATT,
/// NB, NR, AINR (the app's noise reduction, RNNoise) with its amount; AGC
/// (OFF, SLOW, FAST, AUTO, 1KO125). NR and AINR exclude each other, as on
/// the Mac. NB, NR and AINR are locked while a digital app is open. The
/// notch is in the filter popover.
///
/// XIB: DSPViewController.xib (File's Owner: DSPViewController)
///   - preButton, attButton, nbButton, nrButton: UIButton → togglePreamp: …
///   - agcControl: UISegmentedControl (segments set in code) → agcChanged:
///   - ainrButton → toggleAINR:, ainrSlider → ainrLevelChanged:, ainrValue: UILabel
///   - noteLabel: UILabel
/// Every outlet is optional: on the iPhone (Pocket) the quick buttons
/// (PocketDSPBar.xib) have only the five buttons, and the Levels sheet
/// (PocketDSPExtras.xib) only the AINR amount and AGC.
@MainActor
final class DSPViewController: UIViewController, RadioObserver {
    @IBOutlet private var preButton: UIButton?
    @IBOutlet private var attButton: UIButton?
    @IBOutlet private var nbButton: UIButton?
    @IBOutlet private var nrButton: UIButton?
    @IBOutlet private var agcControl: UISegmentedControl?
    @IBOutlet private var ainrButton: UIButton?
    @IBOutlet private var ainrSlider: UISlider?
    @IBOutlet private var ainrValue: UILabel?
    @IBOutlet private var noteLabel: UILabel?

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// The order of the radio's AGC key.
    private var ainrObserver: NSObjectProtocol?

    private static let agcModes: [AGCMode] = [.off, .slow, .fast, .auto]

    static func present(from source: UIView, in host: UIViewController) {
        host.presentPopover(DSPViewController(nibName: "DSPViewController", bundle: nil), from: source)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        agcControl?.removeAllSegments()
        for (i, a) in Self.agcModes.enumerated() { agcControl?.insertSegment(withTitle: a.title, at: i, animated: false) }
        ainrSlider?.minimumValue = Float(AppModel.noiseReductionRange.lowerBound)
        ainrSlider?.maximumValue = Float(AppModel.noiseReductionRange.upperBound)
        ainrValue?.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
        ainrObserver = NotificationCenter.default.addObserver(forName: AppModel.noiseReductionChanged, object: nil,
                                                              queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        radio.addObserver(self)
        update()
        fitPreferredContentSize()
    }

    // MARK: Actions

    @IBAction func togglePreamp(_ sender: Any) { toggle(.preamp) }
    @IBAction func toggleNoiseBlanker(_ sender: Any) { toggle(.noiseBlanker) }

    /// The radio's NR: AINR goes off with it on, as on the Mac.
    @IBAction func toggleNoiseReduction(_ sender: Any) {
        let on = radio.functions[.noiseReduction] != true
        if on { model.setNoiseReduction(false) }
        radio.setFunction(.noiseReduction, on: on)
    }

    /// AINR: the radio's NR goes off with it on.
    @IBAction func toggleAINR(_ sender: Any) {
        let on = !model.noiseReduction
        if on, radio.functions[.noiseReduction] == true { radio.setFunction(.noiseReduction, on: false) }
        model.setNoiseReduction(on)
        update()
    }

    @IBAction func ainrLevelChanged(_ sender: UISlider) {
        model.noiseReductionDB = Double(sender.value).rounded()
        ainrValue?.text = "\(Int(model.noiseReductionDB)) dB"
    }

    private func toggle(_ f: RadioFunction) {
        radio.setFunction(f, on: radio.functions[f] != true)
    }

    @IBAction func toggleAttenuator(_ sender: Any) {
        radio.setAttenuator(radio.attenuator != true)
    }

    @IBAction func agcChanged(_ sender: UISegmentedControl) {
        guard Self.agcModes.indices.contains(sender.selectedSegmentIndex) else { return }
        radio.setAGC(Self.agcModes[sender.selectedSegmentIndex])
    }

    // MARK: Display

    private func show(_ button: UIButton?, title: String, on: Bool, enabled: Bool) {
        guard let button else { return }
        var c: UIButton.Configuration = on ? .filled() : .gray()
        c.title = title
        // One line: on the narrow iPhone "AINR" would wrap.
        c.titleLineBreakMode = .byClipping
        // iPhone: five buttons in a row; a slightly smaller title and
        // narrower side insets, so "AINR" fits.
        if UIDevice.current.userInterfaceIdiom == .phone {
            c.contentInsets.leading = 4
            c.contentInsets.trailing = 4
            c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
                var a = a
                a.font = .systemFont(ofSize: 15, weight: .medium)
                return a
            }
        }
        button.configuration = c
        button.isEnabled = enabled
    }

    private func update() {
        let connected = radio.state.isConnected
        let free = connected && !model.isDigitalApp
        let f = radio.functions
        show(preButton, title: "PRE", on: f[.preamp] == true, enabled: connected)
        show(attButton, title: "ATT", on: radio.attenuator == true, enabled: connected && radio.attenuator != nil)
        show(nbButton, title: "NB", on: f[.noiseBlanker] == true, enabled: free)
        show(nrButton, title: "NR", on: f[.noiseReduction] == true, enabled: free)
        show(ainrButton, title: "AINR", on: model.noiseReduction, enabled: free)
        if let s = ainrSlider, !s.isTracking { s.value = Float(model.noiseReductionDB) }
        ainrValue?.text = "\(Int(model.noiseReductionDB)) dB"

        if let a = radio.agc, let i = Self.agcModes.firstIndex(of: a) {
            agcControl?.selectedSegmentIndex = i
        } else {
            agcControl?.selectedSegmentIndex = UISegmentedControl.noSegment
        }
        agcControl?.isEnabled = radio.canSetAGC && radio.agc != nil

        var notes: [String] = []
        if !connected {
            notes.append("Not connected")
        } else {
            if !radio.hasFirmwareExtensions { notes.append("AGC needs the 1KO125 firmware") }
            if model.isDigitalApp { notes.append("The open app holds NB, NR and AINR") }
        }
        noteLabel?.text = notes.isEmpty ? nil : notes.joined(separator: "\n")
        noteLabel?.isHidden = notes.isEmpty
    }

    // MARK: RadioObserver

    func radio(_ radio: Radio, didChangeState state: TransportState) { update() }
    func radioDidUpdateControls(_ radio: Radio) { update() }
    func radioDidCheckFirmware(_ radio: Radio) { update() }
}
