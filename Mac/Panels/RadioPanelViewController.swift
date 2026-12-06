import AppKit
import ShackCore
import X6100Kit

/// Radio panel: dial, mode, step, direct entry, volume, S-meter, controls
/// and the RX filter.
///
/// XIB: RadioPanelViewController.xib
///   - frequencyView: Custom View, class FrequencyView
///   - modePopup:     NSPopUpButton   → action modeChanged(_:)
///   - stepPopup:     NSPopUpButton   → action stepChanged(_:)
///   - zoomPopup:     NSPopUpButton (items 1x 2x 4x 8x filled in code)
///                    → action zoomChanged(_:): scope zoom, as on the radio
///                    (which keeps one per mode); follows the radio
///   - bandPopup:     NSPopUpButton (Pull Down; items filled in code, the
///                    button reads "BAND") → action bandChosen(_:): tunes
///                    to the frequency and mode the radio last had in the
///                    band (its start the first time); the current ones
///                    are kept for their band (BandMemory)
///   - Options Button (gear, as the filter's, top right) → showOptions(_:):
///                   a popover with optionsView, a top-level view of the
///                   XIB (strong outlet), holding ainrLevelLabel,
///                   ainrLevelSlider and entryField
///   - entryField:    NSTextField     → action goToFrequency(_:) (in the
///                   options popover; it closes after a frequency)
///   - muteButton:    NSButton        → action toggleMute(_:)
///   - volumeSlider:  NSSlider (0…1, Continuous) → action volumeChanged(_:)
///   - sMeterView:    Custom View, class SMeterView
///   - preButton, nbButton, nrButton: NSButton, Type "Push On Push Off"
///                    (or "Toggle") → actions togglePreamp(_:),
///                    toggleNoiseBlanker(_:), toggleNoiseReduction(_:)
///   - rfGainSlider, squelchSlider: NSSlider (Continuous; range set in
///                    code, 0…100) → actions rfGainChanged(_:), squelchChanged(_:)
///   - rfGainLabel, squelchLabel: optional NSTextField labels for the values
///   - powerSlider:  NSSlider (Continuous, 1…100 = 0.1…10 W) → action
///                   powerChanged(_:): TX power (14 0A), both ways: a change
///                   on the radio shows here within a second
///   - powerLabel:   optional NSTextField, the watts ("5.0")
///   - attButton:    NSButton, Type "Push On Push Off" → action toggleAttenuator(_:)
///   - ainrButton:   NSButton, Type "Push On Push Off" → action toggleAINR(_:):
///                   neural noise reduction on the Mac (WDSP NNR; what is
///                   heard only). NR and AINR exclude each
///                   other: turning one on turns the other off.
///   - ainrLevelSlider: NSSlider, optional, continuous, 0…50 → action
///                   ainrLevelChanged(_:): how much the noise is lowered,
///                   in dB (ainrLevelLabel and the tooltip show the value)
///   - agcButton:    NSButton, Type "Push On Push Off" → action cycleAGC(_:):
///                   the AGC as the radio's AGC key (OFF, SLOW, FAST, AUTO;
///                   the title shows it, on when not OFF); right-click or
///                   ⌥-click: a menu with the four. Needs 1KO125 with 16 12.
///   - atuButton:    NSButton, Type "Push On Push Off" → action toggleATU(_:):
///                   the ATU on or off, as the radio's ATU key (never TUNE);
///                   on with a tuning memory for the frequency: white text,
///                   without one: orange, as the radio's label. Needs 1KO125
///                   with 1C 01 and 7E 06.
///   - dnfButton:    NSButton, Type "Push On Push Off" → action toggleNotch(_:)
///                   (needs 1KO125 with 7E 02; off in AM/NFM, like on the radio;
///                   AUTO, width and position are in the filter panel)
///
/// In the digital apps (RTTY, FT8…) mode, NR, NB and DNF are disabled: the
/// app sets them, and puts them back when it closes. FT8/FT4/FT2 also lock
/// tuning (frequency, band, entry, zoom) and squelch: only PRE, ATT, RF
/// gain and the volume stay.
///   - filterContainer: Custom View (plain NSView) where the filter panel
///                    (FilterViewController.xib) is placed, filling it
/// The popup items are filled in code; style the controls in the XIB.
final class RadioPanelViewController: PanelViewController {
    @IBOutlet weak var frequencyView: FrequencyView?
    @IBOutlet weak var modePopup: NSPopUpButton?
    @IBOutlet weak var stepPopup: NSPopUpButton?
    @IBOutlet weak var bandPopup: NSPopUpButton?
    @IBOutlet weak var zoomPopup: NSPopUpButton?
    @IBOutlet weak var entryField: NSTextField?
    /// The options (popover of the gear): top level in the XIB, so held here.
    @IBOutlet var optionsView: NSView?
    @IBOutlet weak var ainrLevelLabel: NSTextField?
    @IBOutlet weak var muteButton: NSButton?
    @IBOutlet weak var volumeSlider: NSSlider?
    @IBOutlet weak var sMeterView: SMeterView?
    @IBOutlet weak var powerSlider: NSSlider?
    @IBOutlet weak var powerLabel: NSTextField?
    @IBOutlet weak var preButton: NSButton?
    @IBOutlet weak var nbButton: NSButton?
    @IBOutlet weak var nrButton: NSButton?
    @IBOutlet weak var ainrButton: NSButton?
    @IBOutlet weak var ainrLevelSlider: NSSlider?
    @IBOutlet weak var attButton: NSButton?
    @IBOutlet weak var dnfButton: NSButton?
    @IBOutlet weak var agcButton: NSButton?
    @IBOutlet weak var atuButton: NSButton?
    @IBOutlet weak var rfGainSlider: NSSlider?
    @IBOutlet weak var squelchSlider: NSSlider?
    @IBOutlet weak var rfGainLabel: NSTextField?
    @IBOutlet weak var squelchLabel: NSTextField?
    @IBOutlet weak var filterContainer: NSView?

    private lazy var filterController = FilterViewController()

    private static let steps: [(title: String, hz: Int)] = [
        ("1 Hz", 1), ("10 Hz", 10), ("50 Hz", 50), ("100 Hz", 100), ("500 Hz", 500),
        ("1 kHz", 1_000), ("5 kHz", 5_000), ("10 kHz", 10_000),
    ]

    override func viewDidLoad() {
        super.viewDidLoad()

        if let modePopup {
            modePopup.removeAllItems()
            modePopup.addItems(withTitles: OperatingMode.allCases.map(\.label))
        }
        if let stepPopup {
            stepPopup.removeAllItems()
            for step in Self.steps {
                stepPopup.addItem(withTitle: step.title)
                stepPopup.lastItem?.tag = step.hz
            }
            if !stepPopup.selectItem(withTag: model.step) {
                stepPopup.selectItem(withTag: 100)
            }
        }
        if let bandPopup { fillBands(bandPopup) }
        if let zoomPopup {
            zoomPopup.removeAllItems()
            for z in ScopeZoom.levels {
                zoomPopup.addItem(withTitle: "\(z)x")
                zoomPopup.lastItem?.tag = z
            }
        }
        entryField?.placeholderString = "kHz or MHz"
        volumeSlider?.minValue = 0
        volumeSlider?.maxValue = 1
        volumeSlider?.doubleValue = Double(model.volume)

        frequencyView?.onChange = { [weak self] hz in self?.radio.setFrequency(hz) }

        if let container = filterContainer {
            addChild(filterController)
            let v = filterController.view
            v.frame = container.bounds
            v.autoresizingMask = [.width, .height]
            container.addSubview(v)
        }

        for slider in [rfGainSlider, squelchSlider].compactMap({ $0 }) {
            slider.minValue = 0
            slider.maxValue = 100
            slider.isContinuous = true
        }
        updateControls()

        updateMuteButton()
        updateEnabled()
        NotificationCenter.default.addObserver(forName: AppModel.appKindChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // (A digital app turns AINR off: AppModel.isDigitalApp.)
                self?.updateEnabled()
                self?.updateControls()
            }
        }
        NotificationCenter.default.addObserver(forName: AppModel.noiseReductionChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateControls() }
        }
        radioDidUpdateFrequency(radio)
        radioDidUpdateMode(radio)
    }

    // MARK: Actions

    @IBAction func modeChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard OperatingMode.allCases.indices.contains(index) else { return }
        radio.setMode(OperatingMode.allCases[index])
    }

    /// HAM bands, CB and freeband, broadcast bands, with separators. In a
    /// pull-down the first item is the button's face.
    private func fillBands(_ popup: NSPopUpButton) {
        popup.pullsDown = true
        popup.removeAllItems()
        popup.addItem(withTitle: "BAND")
        var group: QuickBand.Group?
        for (i, band) in QuickBand.all.enumerated() {
            if let group, group != band.group { popup.menu?.addItem(.separator()) }
            group = band.group
            let item = NSMenuItem(title: band.name, action: nil, keyEquivalent: "")
            item.tag = i + 1
            popup.menu?.addItem(item)
        }
    }

    /// Checks the band the radio is in.
    private func updateBandCheck() {
        guard let popup = bandPopup else { return }
        for item in popup.itemArray where item.tag > 0 {
            let band = QuickBand.all[item.tag - 1]
            item.state = radio.frequency.map(band.contains) == true ? .on : .off
        }
    }

    @IBAction func zoomChanged(_ sender: NSPopUpButton) {
        radio.setScopeZoom(sender.selectedTag())
    }

    @IBAction func bandChosen(_ sender: NSPopUpButton) {
        guard let item = sender.selectedItem, item.tag > 0, QuickBand.all.indices.contains(item.tag - 1) else { return }
        // Back to where the radio last was in that band (frequency and
        // mode), the current ones kept for their band (BandMemory).
        BandMemory.go(to: QuickBand.all[item.tag - 1], radio: radio)
    }

    @IBAction func stepChanged(_ sender: NSPopUpButton) {
        model.step = sender.selectedTag()
    }

    /// Accepts "14074" or "14074.5" (kHz) and "14.074" (MHz, below 100).
    @IBAction func goToFrequency(_ sender: NSTextField) {
        let text = sender.stringValue.replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)
        guard let value = Double(text), value > 0 else {
            if !text.isEmpty { NSSound.beep() }
            return
        }
        let hz = value < 100 ? value * 1_000_000 : value * 1_000
        radio.setFrequency(Int(hz.rounded()))
        sender.stringValue = ""
        if optionsPopover.isShown { optionsPopover.performClose(nil) }
    }

    private lazy var optionsPopover: NSPopover = {
        let p = NSPopover()
        p.behavior = .transient                 // closes on a click outside
        return p
    }()

    /// The gear: AINR level and go to frequency, the field ready to type in.
    @IBAction func showOptions(_ sender: NSButton) {
        let p = optionsPopover
        if p.isShown { p.performClose(nil); return }
        guard let v = optionsView else { return }
        if p.contentViewController == nil {
            let vc = NSViewController()
            vc.view = v
            p.contentViewController = vc
        }
        // Below the gear (in its superview, not flipped: minY is the bottom).
        if let sv = sender.superview, !sv.isFlipped {
            p.show(relativeTo: sender.frame, of: sv, preferredEdge: .minY)
        } else {
            p.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        }
        if let field = entryField, field.isEnabled { v.window?.makeFirstResponder(field) }
    }

    @IBAction func togglePreamp(_ sender: NSButton) {
        radio.setFunction(.preamp, on: sender.state == .on)
    }

    @IBAction func toggleNoiseBlanker(_ sender: NSButton) {
        radio.setFunction(.noiseBlanker, on: sender.state == .on)
    }

    @IBAction func toggleNoiseReduction(_ sender: NSButton) {
        let on = sender.state == .on
        if on { model.setNoiseReduction(false) }
        radio.setFunction(.noiseReduction, on: on)
    }

    @IBAction func ainrLevelChanged(_ sender: NSSlider) {
        model.noiseReductionDB = sender.doubleValue.rounded()
        sender.toolTip = "Noise lowered by up to \(Int(model.noiseReductionDB)) dB"
        ainrLevelLabel?.stringValue = "AINR: noise lowered by up to \(Int(model.noiseReductionDB)) dB"
    }

    @IBAction func toggleAINR(_ sender: NSButton) {
        let on = sender.state == .on
        if on, radio.functions[.noiseReduction] == true {
            radio.setFunction(.noiseReduction, on: false)
        }
        model.setNoiseReduction(on)
    }

    @IBAction func toggleAttenuator(_ sender: NSButton) {
        radio.setAttenuator(sender.state == .on)
    }

    @IBAction func cycleAGC(_ sender: NSButton) {
        guard let a = radio.agc else { return updateControls() }
        if NSEvent.modifierFlags.contains(.option) {
            updateControls()
            agcMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
            return
        }
        radio.setAGC(a.next)
    }

    /// The button's label: AGC-0, AGC-S, AGC-F, AGC-A.
    private static func agcLabel(_ a: AGCMode) -> String {
        switch a {
        case .off: return "AGC-0"
        case .slow: return "AGC-S"
        case .fast: return "AGC-F"
        case .auto: return "AGC-A"
        }
    }

    private func agcMenu() -> NSMenu {
        let m = NSMenu()
        for a in [AGCMode.off, .slow, .fast, .auto] {
            let i = NSMenuItem(title: a.title, action: #selector(agcChosen(_:)), keyEquivalent: "")
            i.target = self
            i.tag = Int(a.rawValue)
            i.state = radio.agc == a ? .on : .off
            m.addItem(i)
        }
        return m
    }

    @objc private func agcChosen(_ sender: NSMenuItem) {
        if let a = AGCMode(rawValue: UInt8(sender.tag)) { radio.setAGC(a) }
    }

    @IBAction func toggleATU(_ sender: NSButton) {
        radio.setATU(sender.state == .on)
    }

    /// The radio's label colour for "on without a tuning memory".
    private static let atuUntunedColor = NSColor(srgbRed: 0xFF / 255.0, green: 0x9F / 255.0, blue: 0x43 / 255.0, alpha: 1)

    private func updateATUButton() {
        guard let b = atuButton else { return }
        let a = radio.atu
        b.state = a?.isOn == true ? .on : .off
        b.isEnabled = radio.canSetATU && a != nil
        let title = "ATU"
        if a?.isOn == true, a?.isTuned == false {
            b.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: b.font ?? NSFont.boldSystemFont(ofSize: 12),
                .foregroundColor: Self.atuUntunedColor,
                .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = .center; return p }(),
            ])
        } else {
            b.title = title
        }
        if radio.state.isConnected, radio.supportsATU == false {
            b.toolTip = "The ATU needs 1KO125 firmware with the 1C 01 and 7E 06 commands."
        } else if a?.isOn == true {
            b.toolTip = a?.isTuned == true ? "ATU on, tuned for this frequency (click: off)"
                : "ATU on, no tuning memory for this frequency: tune on the radio (click: off)"
        } else {
            b.toolTip = "ATU off (click: on, as the radio's ATU key; no tuning from here)"
        }
    }

    @IBAction func toggleNotch(_ sender: NSButton) {
        guard var n = radio.notch else { return updateControls() }
        n.isOn = sender.state == .on
        radio.setNotch(n)
    }

    @IBAction func rfGainChanged(_ sender: NSSlider) {
        radio.setLevel(.rfGain, percent: Int(sender.doubleValue.rounded()))
    }

    @IBAction func squelchChanged(_ sender: NSSlider) {
        radio.setLevel(.squelch, percent: Int(sender.doubleValue.rounded()))
    }

    @IBAction func powerChanged(_ sender: NSSlider) {
        let p = Int(sender.doubleValue.rounded())
        radio.setLevel(.rfPower, percent: p)
        showPower(p)
    }

    private func showPower(_ p: Int?) {
        let text = p.map { String(format: "%.1f", Double($0) / 10) } ?? "–"
        powerLabel?.stringValue = text
        powerSlider?.toolTip = p.map { _ in "TX power \(text) W" } ?? "TX power"
    }

    /// Buttons and sliders show what the radio reports.
    private func updateControls() {
        let f = radio.functions
        preButton?.state = f[.preamp] == true ? .on : .off
        nbButton?.state = f[.noiseBlanker] == true ? .on : .off
        nrButton?.state = f[.noiseReduction] == true ? .on : .off
        ainrButton?.state = model.noiseReduction ? .on : .off
        if let slider = ainrLevelSlider {
            slider.minValue = AppModel.noiseReductionRange.lowerBound
            slider.maxValue = AppModel.noiseReductionRange.upperBound
            slider.isContinuous = true
            slider.doubleValue = model.noiseReductionDB
            slider.toolTip = "Noise lowered by up to \(Int(model.noiseReductionDB)) dB"
        }
        ainrLevelLabel?.stringValue = "AINR: noise lowered by up to \(Int(model.noiseReductionDB)) dB"
        attButton?.state = radio.attenuator == true ? .on : .off
        if let z = radio.scopeZoom { _ = zoomPopup?.selectItem(withTag: z) }
        if let b = agcButton {
            b.title = radio.agc.map(Self.agcLabel) ?? "AGC"
            b.state = radio.agc != nil && radio.agc != .off ? .on : .off
            b.isEnabled = radio.canSetAGC && radio.agc != nil
            b.toolTip = radio.state.isConnected && radio.supportsAGC == false
                ? "The AGC needs 1KO125 firmware with the 16 12 command."
                : "AGC (click: OFF, SLOW, FAST, AUTO as on the radio; right-click or ⌥-click: menu)"
            if b.menu == nil { b.menu = NSMenu() }
            b.menu?.delegate = self
        }
        updateATUButton()
        dnfButton?.state = radio.notch?.isOn == true ? .on : .off
        dnfButton?.isEnabled = radio.canSetNotch && radio.mode != .am && radio.mode != .nfm && !model.isDigitalApp
        dnfButton?.toolTip = radio.state.isConnected && radio.supportsNotch == false
            ? "The notch needs 1KO125 firmware with the 7E 02 command." : nil
        if let v = radio.levels[.rfGain] {
            rfGainSlider?.doubleValue = Double(v)
            rfGainLabel?.stringValue = "\(v)"
        }
        if let v = radio.levels[.squelch] {
            squelchSlider?.doubleValue = Double(v)
            squelchLabel?.stringValue = "\(v)"
        }
        if let v = radio.levels[.rfPower] {
            if let s = powerSlider {
                s.minValue = 1
                s.maxValue = 100
                s.doubleValue = Double(v)
            }
            showPower(v)
        }
        if !radio.state.isConnected {
            rfGainLabel?.stringValue = "–"
            squelchLabel?.stringValue = "–"
            showPower(nil)
        }
    }

    @IBAction func toggleMute(_ sender: Any?) {
        model.isMuted.toggle()
        updateMuteButton()
    }

    @IBAction func volumeChanged(_ sender: NSSlider) {
        model.volume = Float(sender.doubleValue)
        if model.isMuted { toggleMute(sender) }   // moving the slider unmutes
    }

    private func updateMuteButton() {
        guard let muteButton else { return }
        let muted = model.isMuted
        muteButton.image = NSImage(systemSymbolName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                   accessibilityDescription: muted ? "Unmute" : "Mute")
        muteButton.toolTip = muted ? "Unmute" : "Mute"
    }

    private func updateEnabled() {
        let on = radio.state.isConnected
        let free = on && !model.isDigitalApp       // not locked by a digital app
        let tunable = on && !model.isFixedFrequencyApp   // FT8/FT4/FT2: the app picks the frequency
        frequencyView?.isEnabled = tunable
        modePopup?.isEnabled = free
        bandPopup?.isEnabled = tunable
        zoomPopup?.isEnabled = tunable
        entryField?.isEnabled = tunable
        squelchSlider?.isEnabled = tunable
        for control in [preButton, attButton, rfGainSlider] as [NSControl?] {
            control?.isEnabled = on
        }
        for control in [nbButton, nrButton, ainrButton, ainrLevelSlider] as [NSControl?] {
            control?.isEnabled = free
        }
    }

    // MARK: RadioObserver

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        updateEnabled()
        if !state.isConnected, !radio.isActive {
            frequencyView?.frequency = nil
        }
        if !state.isConnected {
            sMeterView?.level = nil
            sMeterView?.transmit = nil
            updateControls()
        }
    }

    override func radioDidUpdateFrequency(_ radio: Radio) {
        frequencyView?.frequency = radio.frequency
        updateBandCheck()
    }

    override func radioDidUpdateControls(_ radio: Radio) {
        // NR turned on from the radio: AINR goes off (they exclude each other).
        if radio.functions[.noiseReduction] == true, model.noiseReduction {
            model.setNoiseReduction(false)
        }
        updateControls()
    }

    override func radioDidUpdateMeter(_ radio: Radio) {
        sMeterView?.level = radio.sMeter
    }

    /// In TX the meter shows power, SWR and ALC (7E 04).
    override func radioDidUpdateTXMeter(_ radio: Radio) {
        updateTXMeter()
    }

    override func radioDidUpdateTransmit(_ radio: Radio) {
        updateTXMeter()
    }

    private func updateTXMeter() {
        if radio.isTransmitting, let m = radio.txMeter, m.isTransmitting {
            sMeterView?.transmit = m
        } else if sMeterView?.transmit != nil {
            sMeterView?.transmit = nil
        }
    }

    override func radioDidUpdateMode(_ radio: Radio) {
        updateControls()   // DNF is off in AM/NFM
        if let mode = radio.mode, let index = OperatingMode.allCases.firstIndex(of: mode) {
            modePopup?.selectItem(at: index)
        }
    }
}

extension RadioPanelViewController: NSMenuDelegate {
    /// Right-click on the AGC button: the four choices.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === agcButton?.menu else { return }
        menu.removeAllItems()
        for i in agcMenu().items {
            i.menu?.removeItem(i)
            menu.addItem(i)
        }
    }
}
