import UIKit
import CoreText
import ShackCore
import X6100Kit

/// The radio panel, at the top in every app: the analog meter (S-meter;
/// power, SWR and ALC in transmit) with the App button under it; the
/// frequency (drag on it to tune, tap for the band popover), step, radio
/// mode, Band / DSP / Levels popovers, volume and mute; the filter display
/// (a tap: the filter and notch popover).
///
/// The App button opens a menu of the apps (`RadioApp`); the choice goes to
/// `onSelectApp` (MainViewController switches the app area and the footer).
///
/// XIB: RadioPanelViewController.xib (File's Owner: RadioPanelViewController):
/// free layout (frames and autoresizing, no constraints), to be arranged in
/// Interface Builder:
///   - sMeterView: View, class SMeterView; appButton: UIButton (menu set in code)
///   - frequencyLabel, stepControl → stepChanged:, − → stepDown:, + → stepUp:
///   - modeControl → modeChanged:, Band → showBands:, DSP → showDSP:, Levels → showLevels:
///   - volumeSlider → volumeChanged:
///   - muteButton: UIButton → toggleMute: (Touch Up Inside): the speaker
///     icon, as on the Mac (set in code: speaker.wave.2.fill /
///     speaker.slash.fill); or, instead, muteSwitch: UISwitch → muteChanged:
///   - filterPreview: View, class FilterShapeView
///   - channelsButton → showChannels:, addChannelButton ("+") → addChannel:
///     (PHONE and RTTY only), scanButton → toggleScan: (PHONE only; touch
///     and hold: the scan options)
///   - atuButton → toggleATU:: the ATU on or off, as the radio's ATU key
///     (never TUNE), as the Mac's: on: the XIB's colour, off: grey; on
///     without a tuning memory for the frequency: orange title, as the
///     radio's label. Needs 1KO125 with 1C 01 and 7E 06.
///   - channelNameLabel: the channel (CHANNELS) or the EiBi station on the
///     frequency, as on the Mac; previousChannelButton → previousChannel:,
///     nextChannelButton → nextChannel: (the CHANNELS list, round)
@MainActor
final class RadioPanelViewController: UIViewController, RadioObserver {
    /// The analog meter; or, instead (the iPhone's FT8 strip, Pocket), the
    /// digital one (bars for S, or PWR, SWR and ALC in transmit).
    @IBOutlet private var sMeterView: SMeterView?
    @IBOutlet private var digitalMeter: DigitalMeterView?
    /// The App menu; none on the iPhone (Pocket), whose tabs choose the app.
    @IBOutlet private var appButton: UIButton?
    @IBOutlet private var frequencyLabel: UILabel!
    // Optional: the iPhone's compact strip in FT8 (Pocket,
    // PocketRadioStrip.xib) has none of them.
    @IBOutlet private var stepControl: UISegmentedControl?
    @IBOutlet private var modeControl: UISegmentedControl?
    @IBOutlet private var filterPreview: FilterShapeView?
    @IBOutlet private var volumeSlider: UISlider?
    @IBOutlet private var muteSwitch: UISwitch?
    @IBOutlet private var muteButton: UIButton?
    @IBOutlet private var channelsButton: UIButton?
    @IBOutlet private var addChannelButton: UIButton?
    @IBOutlet private var scanButton: UIButton?
    @IBOutlet private var channelNameLabel: UILabel?
    @IBOutlet private var atuButton: UIButton?
    /// The XIB's colour of the ATU button (shown while the ATU is on).
    private var atuOnColor: UIColor?
    @IBOutlet private var previousChannelButton: UIButton?
    @IBOutlet private var nextChannelButton: UIButton?

    /// The app chosen in the App menu.
    var onSelectApp: ((RadioApp) -> Void)?

    /// Levels, when the screen shows its own sheet (the iPhone: levels,
    /// AINR and AGC together); nil: the Levels popover.
    var onShowLevels: ((UIButton) -> Void)?

    /// The app shown (the App button's title and the menu's check mark).
    var app: RadioApp = .voice {
        didSet {
            updateAppButton()
            updateChannelButtons()
        }
    }

    /// "Scan AM" (PHONE only).
    private let scanner = BroadcastScanner()

    /// The apps the iPad has so far; the others show, greyed.
    static let availableApps: Set<RadioApp> = [.voice, .cw, .ft8, .rtty, .dsc, .navtex, .wefax, .sstv]

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    private static let modes: [OperatingMode] = [.lsb, .usb, .am, .nfm, .cw]
    private static let steps = [10, 100, 1_000, 10_000]
    private static let stepTitles = ["10 Hz", "100 Hz", "1 kHz", "10 kHz"]

    /// Points of horizontal drag on the frequency for one step.
    private static let pointsPerStep: CGFloat = 14
    private var dragRemainder: CGFloat = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        filterPreview?.takesTouches = false
        filterPreview?.framed = true             // the AF scopes' frame
        filterPreview?.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(filterTapped)))
        // The XIB's font (size and weight), with digits all the same width
        // so the frequency does not jump.
        let f = frequencyLabel.font ?? .systemFont(ofSize: 48, weight: .semibold)
        frequencyLabel.font = UIFont(descriptor: f.fontDescriptor.addingAttributes([
            .featureSettings: [[UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                                UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]],
        ]), size: f.pointSize)
        frequencyLabel.isUserInteractionEnabled = true
        frequencyLabel.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragFrequency(_:))))
        frequencyLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(typeFrequency(_:))))

        stepControl?.removeAllSegments()
        for (i, title) in Self.stepTitles.enumerated() { stepControl?.insertSegment(withTitle: title, at: i, animated: false) }
        stepControl?.selectedSegmentIndex = Self.steps.firstIndex(of: model.step) ?? 1

        modeControl?.removeAllSegments()
        for (i, mode) in Self.modes.enumerated() { modeControl?.insertSegment(withTitle: mode.label, at: i, animated: false) }

        volumeSlider?.minimumValue = 0
        volumeSlider?.maximumValue = 1
        volumeSlider?.value = model.volume
        muteSwitch?.isOn = model.isMuted
        updateMuteButton()

        appButton?.showsMenuAsPrimaryAction = true
        updateAppButton()

        scanner.onState = { [weak self] in self?.updateScanButton() }
        scanButton?.showsMenuAsPrimaryAction = false   // a tap scans, touch and hold: options
        updateScanMenu()
        updateChannelButtons()
        updateATUButton()
        for n in [ChannelLibrary.didChange, ChannelLibrary.scheduleDidLoad] {
            NotificationCenter.default.addObserver(self, selector: #selector(showChannelName), name: n, object: nil)
        }
        showChannelName()

        radio.addObserver(self)
        showFrequency()
        showMode()
        showMeter()
        showTXMeter()
        showFilter()
    }

    // MARK: App

    /// "PHONE" (the app's name) and the menu of the apps, the current one checked. Only
    /// the title changes: the style is the XIB's (Attributes inspector).
    private func updateAppButton() {
        guard let appButton else { return }
        let title = app.title
        appButton.setStyledTitle(title)
        appButton.menu = UIMenu(children: RadioApp.allCases.map { a in
            UIAction(title: a.title, attributes: Self.availableApps.contains(a) ? [] : .disabled,
                     state: a == app ? .on : .off) { [weak self] _ in
                guard let self, a != self.app else { return }
                self.app = a
                self.onSelectApp?(a)
                // Again once the menu has gone: changes made while it is
                // closing can be lost.
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.updateAppButton() } }
            }
        })
    }

    // MARK: Channels and broadcast scan

    /// Channels and "+" in PHONE and RTTY, the scan in PHONE only; leaving
    /// PHONE stops the scan.
    private func updateChannelButtons() {
        let channels = app == .voice || app == .rtty
        channelsButton?.isEnabled = channels
        addChannelButton?.isEnabled = channels
        previousChannelButton?.isEnabled = channels
        nextChannelButton?.isEnabled = channels
        scanButton?.isEnabled = app == .voice
        // The mode is the app's outside PHONE.
        modeControl?.isEnabled = app == .voice
        scanner.isActive = app == .voice
        updateScanButton()
    }

    /// In RTTY a channel gives the frequency only: the app keeps its mode
    /// and filter.
    private var frequencyOnly: Bool { app != .voice }

    @IBAction func showChannels(_ sender: UIButton) {
        ChannelsViewController.present(from: sender, in: self, frequencyOnly: frequencyOnly)
    }

    /// A new channel with the radio's settings now: the name the EiBi
    /// station on the air, else "Channel N", to change before adding.
    @IBAction func addChannel(_ sender: UIButton) {
        guard radio.state.isConnected, let f = radio.frequency else { return }
        let lib = ChannelLibrary.shared
        let mode = radio.mode ?? .usb
        let base = Channel(name: lib.stations(at: f).first?.name ?? lib.newChannelName(), frequency: f, mode: mode,
                        agc: radio.agc ?? .auto, preamp: radio.functions[.preamp] ?? false,
                        attenuator: radio.attenuator ?? false)
        guard lib.channels.count < ChannelFile.maxChannels else {
            let a = UIAlertController(title: "The list is full",
                                      message: "At most \(ChannelFile.maxChannels) channels.", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .cancel))
            present(a, animated: true)
            return
        }
        let a = UIAlertController(title: "New Channel",
                                  message: "\(ChannelsViewController.khz(f)) kHz \(Channel.modeName(mode))",
                                  preferredStyle: .alert)
        a.addTextField { field in
            field.text = base.name
            field.placeholder = "Up to \(Channel.nameMax) characters"
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .words
        }
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let add = UIAlertAction(title: "Add", style: .default) { [weak a] _ in
            let name = (a?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            var c = base
            c.name = String(name.prefix(Channel.nameMax))
            ChannelLibrary.shared.add(c)
        }
        a.addAction(add)
        a.preferredAction = add
        present(a, animated: true)
    }

    /// The channel on the frequency (CHANNELS), else the EiBi station on
    /// the air ("+2" when there are more); empty if neither.
    @objc private func showChannelName() {
        guard let label = channelNameLabel else { return }
        guard radio.state.isConnected, let f = radio.frequency else {
            label.text = ""
            shownNameFrequency = nil
            return
        }
        shownNameFrequency = f
        let lib = ChannelLibrary.shared
        if let c = lib.channel(at: f) {
            label.text = c.name.uppercased()
            return
        }
        let st = lib.stations(at: f)
        label.text = st.first.map { $0.name.uppercased() + (st.count > 1 ? "  +\(st.count - 1)" : "") } ?? ""
    }

    // MARK: ATU

    @IBAction func toggleATU(_ sender: UIButton) {
        radio.setATU(!(radio.atu?.isOn ?? false))
        updateATUButton()
    }

    /// The radio's label colour for "on without a tuning memory".
    private static let atuUntunedColor = UIColor(red: 0xFF / 255.0, green: 0x9F / 255.0, blue: 0x43 / 255.0, alpha: 1)

    /// As the Mac's: on (the XIB's colour) or off (grey); on without a
    /// tuning memory for the frequency: orange title. Only the colours
    /// change: font and shape are the XIB's.
    private func updateATUButton() {
        guard let b = atuButton, var c = b.configuration else { return }
        if atuOnColor == nil { atuOnColor = c.baseBackgroundColor ?? .tintColor }
        let a = radio.atu
        let on = a?.isOn == true
        c.baseBackgroundColor = on ? atuOnColor : .systemGray
        c.baseForegroundColor = on && a?.isTuned == false ? Self.atuUntunedColor : .white
        b.configuration = c
        b.isEnabled = radio.canSetATU && a != nil
        if radio.state.isConnected, radio.supportsATU == false {
            b.accessibilityHint = "The ATU needs 1KO125 firmware with the 1C 01 and 7E 06 commands."
        } else if on {
            b.accessibilityHint = a?.isTuned == true ? "ATU on, tuned for this frequency"
                : "ATU on, no tuning memory for this frequency: tune on the radio"
        } else {
            b.accessibilityHint = "ATU off"
        }
    }

    /// The frequency the name was found for.
    private var shownNameFrequency: Int?

    @IBAction func previousChannel(_ sender: UIButton) { stepChannel(up: false) }
    @IBAction func nextChannel(_ sender: UIButton) { stepChannel(up: true) }

    /// The channel stepped to last (two channels can share a frequency).
    private var lastChannelID: UUID?

    /// The next (previous) channel in the CHANNELS list after the one the
    /// radio is on, round; off any channel, the first (last). As the Mac;
    /// in RTTY the frequency only.
    private func stepChannel(up: Bool) {
        let list = ChannelLibrary.shared.channels
        guard radio.state.isConnected, let f = radio.frequency, !list.isEmpty else { return }
        let on: (Channel) -> Bool = { abs($0.frequency - f) <= 500 }     // as channel(at:)
        let here = list.firstIndex { $0.id == lastChannelID && on($0) } ?? list.firstIndex(where: on)
        let i = here.map { ($0 + (up ? 1 : list.count - 1)) % list.count } ?? (up ? 0 : list.count - 1)
        let c = list[i]
        lastChannelID = c.id
        scanner.stop()
        let frequencyOnly = self.frequencyOnly
        ChannelLibrary.shared.tune(c, radio: radio, frequencyOnly: frequencyOnly)
        // On a band change the radio goes back to the band's mode: the
        // channel's again once it has moved.
        if !frequencyOnly {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.radio.frequency == c.frequency, self.radio.mode != c.mode else { return }
                    self.radio.setMode(c.mode)
                }
            }
        }
        showChannelName()
    }

    @IBAction func toggleScan(_ sender: UIButton) {
        if scanner.isRunning { scanner.stop() } else { scanner.press() }
    }

    private func updateScanButton() {
        // Short on the iPhone (Pocket), whose button is a quarter of the row.
        if UIDevice.current.userInterfaceIdiom == .phone {
            scanButton?.setStyledTitle(scanner.isRunning ? "Stop" : "Scan")
        } else {
            scanButton?.setStyledTitle(scanner.isRunning ? "Stop Scan" : "Scan AM")
        }
    }

    /// The scan options, as on the Mac: channels, wait, level, audio.
    private func updateScanMenu() {
        let o = scanner.options
        func pick<T: Equatable>(_ title: String, _ values: [T], _ current: T, _ label: (T) -> String,
                                _ set: @escaping (inout BroadcastScanOptions, T) -> Void) -> UIMenu {
            UIMenu(title: title, options: .displayInline, children: values.map { v in
                UIAction(title: label(v), state: v == current ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    var n = self.scanner.options
                    set(&n, v)
                    self.scanner.setOptions(n)
                    self.updateScanMenu()
                }
            })
        }
        let channels = UIMenu(title: "Channels", options: .displayInline,
                              children: BroadcastScanOptions.channelChoices.map { choice in
            UIAction(title: choice.1, state: choice.0 == o.channels ? .on : .off) { [weak self] _ in
                guard let self else { return }
                var n = self.scanner.options
                n.channels = choice.0
                self.scanner.setOptions(n)
                self.updateScanMenu()
            }
        })
        let defaults = UIAction(title: "Defaults", image: UIImage(systemName: "arrow.counterclockwise"),
                                attributes: o == .defaults ? .disabled : []) { [weak self] _ in
            self?.scanner.setOptions(.defaults)
            self?.updateScanMenu()
        }
        scanButton?.menu = UIMenu(title: "Scan Options", children: [
            channels,
            pick("Wait (after tuning)", BroadcastScanOptions.waits, o.wait, { String(format: "%.1f s", $0) }) { $0.wait = $1 },
            pick("Carrier level over noise", BroadcastScanOptions.levels, o.level, { String(format: "%.0f dB", $0) }) { $0.level = $1 },
            pick("Audio over noise", BroadcastScanOptions.audios, o.audio, { String(format: "%.0f dB", $0) }) { $0.audio = $1 },
            UIMenu(options: .displayInline, children: [defaults]),
        ])
    }

    // MARK: Tuning

    @IBAction func stepDown(_ sender: Any) { model.step(by: -1) }
    @IBAction func stepUp(_ sender: Any) { model.step(by: 1) }

    @IBAction func stepChanged(_ sender: UISegmentedControl) {
        guard Self.steps.indices.contains(sender.selectedSegmentIndex) else { return }
        model.step = Self.steps[sender.selectedSegmentIndex]
    }

    /// Drag right to go up, left to go down, one step every few points.
    @objc private func dragFrequency(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            dragRemainder = 0
        case .changed:
            dragRemainder += pan.translation(in: frequencyLabel).x
            pan.setTranslation(.zero, in: frequencyLabel)
            let steps = Int(dragRemainder / Self.pointsPerStep)
            if steps != 0 {
                dragRemainder -= CGFloat(steps) * Self.pointsPerStep
                model.step(by: steps)
            }
        default:
            break
        }
    }

    /// Tap on the frequency: the band and frequency popover.
    @objc private func typeFrequency(_ tap: UITapGestureRecognizer) {
        BandViewController.present(from: frequencyLabel, in: self)
    }

    @IBAction func showBands(_ sender: UIButton) {
        BandViewController.present(from: sender, in: self)
    }

    @objc private func filterTapped() {
        guard let filterPreview else { return }
        FilterViewController.present(from: filterPreview, in: self)
    }

    /// The filter display: not touched here, it only shows.
    private func showFilter() {
        let connected = radio.state.isConnected
        guard let filterPreview else { return }
        filterPreview.mode = connected ? radio.mode : nil
        filterPreview.dial = connected ? radio.frequency : nil
        filterPreview.cwPitch = radio.cwPitch
        filterPreview.edges = connected ? radio.filterEdges : nil
        filterPreview.notch = connected ? radio.notch : nil
        filterPreview.isEditable = radio.canSetFilter && radio.filterEdges != nil && !model.isDigitalApp
    }

    @IBAction func showDSP(_ sender: UIButton) {
        DSPViewController.present(from: sender, in: self)
    }

    @IBAction func showLevels(_ sender: UIButton) {
        if let onShowLevels {
            onShowLevels(sender)
            return
        }
        LevelsViewController.present(from: sender, in: self)
    }

    /// "14.074.000", with a figure space before one-digit MHz so the width
    /// never changes.
    private static func format(_ hz: Int) -> String {
        let mhz = hz / 1_000_000, khz = (hz / 1_000) % 1_000, h = hz % 1_000
        return (mhz < 10 ? "\u{2007}\(mhz)" : "\(mhz)") + String(format: ".%03d.%03d", khz, h)
    }

    private func showFrequency() {
        frequencyLabel.text = radio.frequency.map(Self.format) ?? "--.---.---"
    }

    // MARK: Mode

    @IBAction func modeChanged(_ sender: UISegmentedControl) {
        guard Self.modes.indices.contains(sender.selectedSegmentIndex) else { return }
        radio.setMode(Self.modes[sender.selectedSegmentIndex])
    }

    private func showMode() {
        if let mode = radio.mode, let i = Self.modes.firstIndex(of: mode) {
            modeControl?.selectedSegmentIndex = i
        } else {
            modeControl?.selectedSegmentIndex = UISegmentedControl.noSegment
        }
    }

    // MARK: Meter

    private func showMeter() {
        sMeterView?.level = radio.state.isConnected ? radio.sMeter : nil
        digitalMeter?.level = radio.state.isConnected ? radio.sMeter : nil
    }

    /// The meter becomes power, SWR and ALC while the radio transmits.
    private func showTXMeter() {
        let m = radio.txMeter.flatMap { $0.isTransmitting ? $0 : nil }
        if let m {
            sMeterView?.transmit = m
        } else if sMeterView?.transmit != nil {
            sMeterView?.transmit = nil
        }
        digitalMeter?.transmit = m
    }

    // MARK: Audio

    @IBAction func volumeChanged(_ sender: UISlider) { model.volume = sender.value }
    @IBAction func muteChanged(_ sender: UISwitch) {
        model.isMuted = sender.isOn
        updateMuteButton()
    }

    @IBAction func toggleMute(_ sender: Any) {
        model.isMuted.toggle()
        muteSwitch?.isOn = model.isMuted
        updateMuteButton()
    }

    /// The speaker, as on the Mac: waves when on, crossed out when muted.
    /// Only the image changes: the rest of the style is the XIB's.
    private func updateMuteButton() {
        guard let b = muteButton else { return }
        let muted = model.isMuted
        let image = UIImage(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        if var c = b.configuration {
            c.image = image
            b.configuration = c
        } else {
            b.setImage(image, for: .normal)
        }
        b.accessibilityLabel = muted ? "Unmute" : "Mute"
    }

    // MARK: RadioObserver

    func radioDidUpdateFrequency(_ radio: Radio) {
        showFrequency()
        if radio.frequency != shownNameFrequency { showChannelName() }
        filterPreview?.dial = radio.frequency
    }

    func radioDidUpdateMode(_ radio: Radio) {
        showMode()
        showFilter()
    }

    func radioDidUpdateFilter(_ radio: Radio) { showFilter() }
    func radioDidUpdateControls(_ radio: Radio) {
        showFilter()
        updateATUButton()
    }
    func radio(_ radio: Radio, didReceive scope: ScopeFrame) { filterPreview?.showSpectrum(scope) }
    func radio(_ radio: Radio, didChangeState state: TransportState) {
        showChannelName()
        updateATUButton()
    }
    func radioDidUpdateMeter(_ radio: Radio) { showMeter() }
    func radioDidUpdateTXMeter(_ radio: Radio) { showTXMeter() }
    func radioDidCheckFirmware(_ radio: Radio) {
        showFilter()
        updateATUButton()
    }
}
