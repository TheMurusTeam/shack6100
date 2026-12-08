import AppKit
import ShackCore
import X6100Kit

/// SSTV in the footer: the usual SSTV frequencies, the TX mode, TX, Halt,
/// the other station's call (for the {CALL} placeholder of the TX picture;
/// no RST field, 2026-12-06: {RST} is the panel's report), the level
/// (shared with the other digital apps) and the time on the air.
///
/// XIB: SSTVTXBarViewController.xib (624 × 48; position, fonts and colours
/// are the XIB's, the code fills the mode list and sets texts and states)
///   - bandPopup:   NSPopUpButton, Pull Down, as TX → bandChosen(_:): the
///                  SSTV frequencies (SSTVFrequencies, in code); the title is
///                  the band the dial is on, else "SSTV"
///   - modePopup:   NSPopUpButton → modeChosen(_:) (the 7 TX modes, in code)
///   - txButton:    NSButton → transmit(_:)
///   - haltButton:  NSButton → halt(_:)
///   - callField:   NSTextField (DX call, {CALL}) → callChanged(_:),
///                  delegate File's Owner (follows the typing)
///   - levelSlider: NSSlider (continuous) → levelChanged(_:)
///   - levelLabel:  NSTextField ("Level −10 dB")
///   - infoLabel:   NSTextField, 2 lines (size and time; while sending the
///                  time left and ALC; why TX did not start)
final class SSTVTXBarViewController: PanelViewController {
    private weak var panel: SSTVContextViewController?
    @IBOutlet weak var modePopup: NSPopUpButton?
    @IBOutlet weak var txButton: NSButton?
    @IBOutlet weak var haltButton: NSButton?
    @IBOutlet weak var levelSlider: NSSlider?
    @IBOutlet weak var levelLabel: NSTextField?
    @IBOutlet weak var infoLabel: NSTextField?
    @IBOutlet weak var callField: NSTextField?
    @IBOutlet weak var bandPopup: NSPopUpButton?
    private var timer: Timer?
    /// A message (why TX did not start, why it stopped) shown until then.
    private var noticeUntil = Date.distantPast

    init(panel: SSTVContextViewController) {
        self.panel = panel
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("Made in code")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let p = modePopup {
            p.removeAllItems()
            for (i, m) in SSTVMode.transmit.enumerated() {
                p.addItem(withTitle: m.name)
                p.lastItem?.tag = i
            }
            p.selectItem(withTag: SSTVMode.transmit.firstIndex(of: panel?.txMode ?? SSTVMode.transmit[4]) ?? 4)
        }
        if let s = levelSlider {
            s.minValue = AppModel.digitalLevelRange.lowerBound
            s.maxValue = AppModel.digitalLevelRange.upperBound
            s.doubleValue = model.digitalLevelDB
        }
        callField?.stringValue = panel?.dxCall ?? ""
        callField?.delegate = self
        fillBandPopup()
        infoLabel?.maximumNumberOfLines = 2            // size / time on two lines
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    override func panelWillClose() {
        timer?.invalidate()
        timer = nil
    }

    @IBAction func modeChosen(_ sender: NSPopUpButton) {
        let i = sender.selectedTag()
        guard SSTVMode.transmit.indices.contains(i) else { return }
        panel?.txMode = SSTVMode.transmit[i]
        refresh()
    }

    @IBAction func callChanged(_ sender: Any?) {
        guard let callField else { return }
        let call = callField.stringValue.trimmingCharacters(in: .whitespaces).uppercased()
        if callField.stringValue != call { callField.stringValue = call }
        if panel?.dxCall != call { panel?.dxCall = call }
    }

    // MARK: Frequencies

    /// A pull-down: its first item is the title (the band the dial is on,
    /// else "SSTV"), then the frequencies.
    private func fillBandPopup() {
        guard let p = bandPopup else { return }
        p.pullsDown = true
        p.removeAllItems()
        p.addItem(withTitle: "SSTV")
        for (i, e) in SSTVFrequencies.all.enumerated() {
            p.addItem(withTitle: e.title)
            p.lastItem?.tag = i
        }
        updateBandPopup()
    }

    private func updateBandPopup() {
        guard let p = bandPopup, let first = p.item(at: 0) else { return }
        let here = SSTVFrequencies.entry(at: radio.frequency)
        first.title = here?.band ?? "SSTV"
        for item in p.itemArray.dropFirst() {
            item.state = SSTVFrequencies.all.indices.contains(item.tag) && SSTVFrequencies.all[item.tag] == here ? .on : .off
        }
        p.isEnabled = radio.state.isConnected && !radio.transmitRequested
    }

    @IBAction func bandChosen(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem - 1
        guard SSTVFrequencies.all.indices.contains(i) else { return }
        radio.setFrequency(SSTVFrequencies.all[i].hz)     // the app keeps LSB-D / USB-D
        updateBandPopup()
    }

    private func notice(_ text: String) {
        infoLabel?.stringValue = text
        noticeUntil = Date().addingTimeInterval(6)
    }

    @IBAction func transmit(_ sender: Any?) {
        callChanged(nil)
        if let why = panel?.transmit() { notice(why) }
        refresh()
    }

    @IBAction func halt(_ sender: Any?) {
        radio.stopTransmit()
        refresh()
    }

    @IBAction func levelChanged(_ sender: NSSlider) {
        model.digitalLevelDB = sender.doubleValue
        refresh()
    }

    private static func time(_ s: Double) -> String {
        let n = max(Int(s.rounded()), 0)
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    private func refresh() {
        let on = radio.transmitRequested
        txButton?.isEnabled = !on && radio.canTransmit && panel?.hasPicture == true
        txButton?.toolTip = FirmwareCheck.transmitNote(radio)
        haltButton?.isEnabled = on
        modePopup?.isEnabled = !on
        updateBandPopup()
        levelSlider?.doubleValue = model.digitalLevelDB
        levelLabel?.stringValue = String(format: "Level %.0f dB", model.digitalLevelDB)
        let mode = panel?.txMode ?? SSTVMode.transmit[4]
        if on, let elapsed = radio.transmitElapsed {
            let left = SSTVEncoder.seconds(mode) - elapsed
            var alc = ""
            if let m = radio.txMeter { alc = String(format: " ALC %.1f", m.alc) }
            infoLabel?.stringValue = "Sending \(mode.name)\n\(Self.time(left)) left\(alc)"
        } else if Date() >= noticeUntil {
            infoLabel?.stringValue = "\(mode.width) × \(mode.height)\n\(Self.time(SSTVEncoder.seconds(mode))) on the air"
        }
    }

    override func radioDidUpdateTransmit(_ radio: Radio) {
        refresh()
    }

    override func radio(_ radio: Radio, transmitDidStop reason: String) {
        notice(reason)
    }
}

extension SSTVTXBarViewController: NSTextFieldDelegate {
    /// The picture follows the typing.
    func controlTextDidChange(_ obj: Notification) {
        callChanged(nil)
    }
}
