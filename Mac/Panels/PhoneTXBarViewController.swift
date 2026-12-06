import AppKit
import X6100Kit

/// TX bar of PHONE, shown in the footer: phone from the system
/// microphone.
///
/// XIB: PhoneTXBarViewController.xib (about 624 × 48)
///   - micGainSlider: NSSlider, continuous, min −30 max 10
///                    → action micGainChanged(_:)
///   - micGainLabel:  NSTextField (Label), optional: "−12 dB"
///   - txTimeLabel:   NSTextField (Label), optional: time on the air
///   - micLevelView:  Custom View, class MicLevelView (level sent to the
///                    radio, after the gain); shown only in TX
///   - txButton:      NSButton, Type "Push On Push Off", title TX
///                    → action toggleTransmit(_:); red while the radio is
///                    transmitting
///
/// Transmitting stops by itself after 3 minutes, on disconnection, when
/// the Mac goes to sleep, and in CW.
final class PhoneTXBarViewController: PanelViewController {
    @IBOutlet weak var micGainSlider: NSSlider?
    @IBOutlet weak var micGainLabel: NSTextField?
    @IBOutlet weak var txTimeLabel: NSTextField?
    @IBOutlet weak var micLevelView: MicLevelView?
    @IBOutlet weak var txButton: NSButton?

    private var txTimer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        if let slider = micGainSlider {
            slider.minValue = Radio.micGainRange.lowerBound
            slider.maxValue = Radio.micGainRange.upperBound
            slider.isContinuous = true
            slider.doubleValue = model.micGainDB
        }
        updateMicGainLabel()
        updateTransmit()
    }

    /// Leaving PHONE ends a phone transmission: the next app changes
    /// mode and filter, and must not go on the air with the microphone.
    override func panelWillClose() {
        txTimer?.invalidate()
        txTimer = nil
        if radio.transmitSource == .microphone { radio.stopTransmit() }
    }

    @IBAction func toggleTransmit(_ sender: NSButton) {
        radio.setTransmit(sender.state == .on)
        updateTransmit()
    }

    /// 1 dB steps; works while transmitting.
    @IBAction func micGainChanged(_ sender: NSSlider) {
        let db = sender.doubleValue.rounded()
        model.micGainDB = db
        updateMicGainLabel()
    }

    private func updateMicGainLabel() {
        let db = Int(model.micGainDB.rounded())
        // Typographic minus, as on the radio's displays.
        micGainLabel?.stringValue = db < 0 ? "−\(-db) dB" : db > 0 ? "+\(db) dB" : "0 dB"
    }

    /// Button, time and timer follow the radio. Only the microphone's
    /// transmissions belong to this bar.
    private func updateTransmit() {
        let mine = radio.transmitRequested && radio.transmitSource == .microphone
        txButton?.state = mine ? .on : .off
        txButton?.isEnabled = mine || (radio.canTransmit && !radio.transmitRequested)
        txButton?.toolTip = FirmwareCheck.transmitNote(radio)
        // Red only when the radio really transmits (also if keyed on the radio).
        let onAir = radio.isTransmitting
        txButton?.bezelColor = onAir ? .systemRed : nil
        txButton?.contentTintColor = onAir ? .white : nil
        if mine, txTimer == nil {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateTxTime() }
            }
            RunLoop.main.add(timer, forMode: .common)
            txTimer = timer
        } else if !mine {
            txTimer?.invalidate()
            txTimer = nil
        }
        if !mine { micLevelView?.level = 0 }
        // The microphone's level only while transmitting from it.
        micLevelView?.isHidden = !mine
        updateTxTime()
    }

    private func updateTxTime() {
        guard let label = txTimeLabel else { return }
        guard radio.transmitSource == .microphone, let elapsed = radio.transmitElapsed else {
            label.stringValue = ""
            return
        }
        let s = Int(elapsed)
        let limit = Int(Radio.transmitLimit)
        label.stringValue = String(format: "%d:%02d / %d:%02d", s / 60, s % 60, limit / 60, limit % 60)
    }

    // MARK: RadioObserver

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        updateTransmit()
    }

    override func radioDidUpdateTransmit(_ radio: Radio) {
        updateTransmit()
    }

    override func radio(_ radio: Radio, transmitDidStop reason: String) {
        updateTransmit()
    }

    override func radio(_ radio: Radio, micLevel: Float) {
        guard radio.transmitSource == .microphone else { return }
        micLevelView?.level = micLevel
    }

    override func radioDidUpdateMode(_ radio: Radio) {
        updateTransmit()
    }
}
