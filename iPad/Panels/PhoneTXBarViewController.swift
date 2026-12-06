import UIKit
import ShackCore
import X6100Kit

/// PHONE's part of the footer, as the Mac's PhoneTXBarViewController: the
/// TX button (on/off), the microphone level over it (only while
/// transmitting) and the microphone gain.
///
/// XIB: PhoneTXBarViewController.xib (File's Owner: PhoneTXBarViewController)
///   - txButton → toggleTransmit:, micLevelBar: UIProgressView
///   - micGainSlider → micGainChanged:, micGainLabel: UILabel
@MainActor
final class PhoneTXBarViewController: UIViewController, RadioObserver {
    @IBOutlet private var txButton: UIButton!
    @IBOutlet private var micLevelBar: UIProgressView!
    @IBOutlet private var micGainSlider: UISlider!
    @IBOutlet private var micGainLabel: UILabel!

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        micGainSlider.minimumValue = Float(Radio.micGainRange.lowerBound)
        micGainSlider.maximumValue = Float(Radio.micGainRange.upperBound)
        micGainSlider.value = Float(model.micGainDB)
        micLevelBar.progress = 0
        radio.addObserver(self)
        showMicGain()
        showTransmit()
    }

    @IBAction func micGainChanged(_ sender: UISlider) {
        model.micGainDB = Double(sender.value).rounded()
        showMicGain()
    }

    private func showMicGain() {
        micGainLabel.text = String(format: "%+.0f dB", model.micGainDB)
    }

    /// TX on/off, as the Mac's footer button.
    @IBAction func toggleTransmit(_ sender: Any) {
        radio.setTransmit(!radio.transmitRequested)
    }

    private func showTransmit() {
        let on = radio.transmitRequested
        txButton.configuration = .footer(on ? "TX ON" : "TX", color: on ? .systemRed : nil)
        txButton.isEnabled = on || radio.canTransmit
        // The microphone level, over the TX button, only while transmitting
        // (alpha, not hidden: the button does not move).
        micLevelBar.alpha = on ? 1 : 0
        if !on { micLevelBar.progress = 0 }
    }

    func radioDidUpdateMode(_ radio: Radio) { showTransmit() }
    func radioDidUpdateTransmit(_ radio: Radio) { showTransmit() }
    func radioDidCheckFirmware(_ radio: Radio) { showTransmit() }
    func radio(_ radio: Radio, micLevel: Float) { micLevelBar.progress = micLevel }
}
