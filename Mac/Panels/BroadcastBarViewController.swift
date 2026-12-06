import AppKit
import ShackCore
import X6100Kit

/// PHONE: the strip between the radio panel and the scope.
///
/// XIB: BroadcastBarViewController.xib (1004 × 40; position, fonts and
/// colours are the XIB's, the code only sets texts and states)
///   - scanButton:  NSButton → scanPressed(_:): "Scan AM Broadcast": AM,
///                  filter 5 kHz, then the next station up (the 1KO125
///                  firmware's broadcast scan on the scope frames, X6100Kit
///                  BroadcastScan); pressed while it measures: stop ("Stop
///                  Scan")
///   - nameLabel:   NSTextField: the name of the frequency the radio is on,
///                  in capitals, always up to date (VFO, scan, channels): a
///                  channel of CHANNELS first (±500 Hz), else the stations
///                  EiBi says are on the air (±2 kHz), the nearest first
///                  ("+2": more, in the tooltip)
///   - previousChannelButton, nextChannelButton: NSButton (◀ ▶) →
///                  previousChannel(_:) / nextChannel(_:): the channels of
///                  CHANNELS in their list order, from the one the radio is
///                  on, round; off with no channels
///   - scanOptionsButton: NSButton (gear) → showScanOptions(_:): a popover
///                  with scanOptionsView, a top-level view of the XIB (strong
///                  outlet): channelsPopup, waitPopup, levelPopup,
///                  audioPopup → scanOptionChanged(_:) (filled in code),
///                  Defaults → scanDefaults(_:) (BroadcastScanOptions)
///   - addChannelButton: NSButton ("Add Chan") → showAddChannel(_:): a
///                  popover with addChannelView, a top-level view (strong
///                  outlet): addChannelInfoLabel (frequency and mode),
///                  addChannelNameField (the EiBi name, or "Channel N" as on
///                  the radio), Cancel → cancelAddChannel(_:), Add →
///                  addChannel(_:) (Return): a channel of CHANNELS with the
///                  radio's frequency, mode, AGC, PRE and ATT
///   - stationInfoButton: NSButton (info.circle, left of Add Chan) →
///                  showStationInfo(_:): StationInfoSheetController, a sheet
///                  with what EiBi has on the air on the radio's frequency
final class BroadcastBarViewController: PanelViewController {
    static let height: CGFloat = 40
    static let amFilter = FilterEdges(low: 0, high: 5000)

    @IBOutlet weak var scanButton: NSButton?
    @IBOutlet weak var nameLabel: NSTextField?
    @IBOutlet weak var previousChannelButton: NSButton?
    @IBOutlet weak var nextChannelButton: NSButton?
    @IBOutlet weak var scanOptionsButton: NSButton?
    @IBOutlet weak var addChannelButton: NSButton?
    @IBOutlet weak var stationInfoButton: NSButton?
    /// The popovers' contents: top level in the XIB, so held here.
    @IBOutlet var scanOptionsView: NSView?
    @IBOutlet var addChannelView: NSView?
    @IBOutlet weak var channelsPopup: NSPopUpButton?
    @IBOutlet weak var waitPopup: NSPopUpButton?
    @IBOutlet weak var levelPopup: NSPopUpButton?
    @IBOutlet weak var audioPopup: NSPopUpButton?
    @IBOutlet weak var addChannelInfoLabel: NSTextField?
    @IBOutlet weak var addChannelNameField: NSTextField?

    private let scan = BroadcastScan()
    private var timer: Timer?
    private var minuteTimer: Timer?
    private var shownFrequency: Int?
    private var wantAMFilter = false

    override func viewDidLoad() {
        super.viewDidLoad()
        nameLabel?.stringValue = ""              // the XIB's sample text
        scan.tune = { [weak self] hz in self?.tune(hz) }
        scan.stateChanged = { [weak self] in self?.syncButton() }
        scan.scheduleFrequencies = { lo, hi, onAir in
            ChannelLibrary.shared.schedule?.frequencies(from: lo, to: hi, onAirNow: onAir) ?? []
        }
        scan.describe = { hz in ChannelLibrary.shared.stations(at: hz).first?.name ?? "" }
        for n in [ChannelLibrary.didChange, ChannelLibrary.scheduleDidLoad] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshName), name: n, object: nil)
        }
        // The schedule changes with the hour.
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshName() }
        }
        RunLoop.main.add(t, forMode: .common)
        minuteTimer = t
        scanButton?.toolTip = "AM with a 5 kHz filter, then the next broadcast station up "
            + "(the band of the dial, then the next ones); press again while it looks to stop"
        previousChannelButton?.toolTip = "The channel below (CHANNELS)"
        nextChannelButton?.toolTip = "The channel above (CHANNELS)"
        addChannelButton?.toolTip = "A channel of CHANNELS on this frequency, with the mode, AGC, PRE and ATT"
        fillScanOptions()
        BroadcastScanOptions.saved.apply(to: scan)
        syncButton()
        refreshName()
    }

    /// Leaving PHONE (or the window): the scan stops, and AM is no longer
    /// kept (the next app sets its own mode: keeping AM against it made the
    /// two set the mode back and forth without end, 2026-11-30).
    func stop() {
        scan.stop(nil)
        stopTimer()
        holdAMUntil = 0
        wantAMFilter = false
    }

    /// The strip is shown (PHONE): only then it acts on the radio.
    private var isShown: Bool { isViewLoaded && !view.isHidden }

    // MARK: Name

    @objc private func refreshName() {
        syncChannelButtons()
        guard let f = radio.frequency, radio.state.isConnected else {
            nameLabel?.stringValue = ""
            nameLabel?.toolTip = nil
            return
        }
        shownFrequency = f
        let lib = ChannelLibrary.shared
        if let c = lib.channel(at: f) {
            nameLabel?.stringValue = c.name.uppercased()
            nameLabel?.toolTip = "Channel: \(c.name)"
            return
        }
        let st = lib.stations(at: f)
        guard let first = st.first else {
            nameLabel?.stringValue = ""
            nameLabel?.toolTip = nil
            return
        }
        nameLabel?.stringValue = first.name.uppercased() + (st.count > 1 ? "  +\(st.count - 1)" : "")
        nameLabel?.toolTip = st.prefix(12).map {
            String(format: "%.1f kHz  ", $0.khz) + "\($0.name)  \($0.language)  \($0.target)  \($0.time) UTC"
        }.joined(separator: "\n")
    }

    // MARK: Channels

    private func syncChannelButtons() {
        let on = radio.state.isConnected && !ChannelLibrary.shared.channels.isEmpty
        previousChannelButton?.isEnabled = on
        nextChannelButton?.isEnabled = on
        addChannelButton?.isEnabled = radio.state.isConnected && radio.frequency != nil
        stationInfoButton?.isEnabled = radio.state.isConnected && radio.frequency != nil
    }

    // MARK: Station info

    @IBAction func showStationInfo(_ sender: Any?) {
        guard radio.state.isConnected, let f = radio.frequency, let w = view.window else { return }
        StationInfoSheetController.show(over: w, hz: f)
    }

    // MARK: Add a channel

    private lazy var addChannelPopover: NSPopover = {
        let p = NSPopover()
        p.behavior = .transient                 // closes on a click outside
        return p
    }()

    /// What the new channel is made of, when the popover opened.
    private var pendingChannel: Channel?

    @IBAction func showAddChannel(_ sender: NSButton) {
        let p = addChannelPopover
        if p.isShown { p.performClose(nil); return }
        guard radio.state.isConnected, let f = radio.frequency, let v = addChannelView else { return }
        let lib = ChannelLibrary.shared
        // As the radio: the station EiBi says is on the air, else "Channel N".
        let name = lib.stations(at: f).first?.name ?? lib.newChannelName()
        let mode = radio.mode ?? .usb
        pendingChannel = Channel(name: name, frequency: f, mode: mode, agc: radio.agc ?? .auto,
                                 preamp: radio.functions[.preamp] ?? false, attenuator: radio.attenuator ?? false)
        addChannelInfoLabel?.textColor = .secondaryLabelColor
        addChannelInfoLabel?.stringValue = "New channel: \(Self.khz(f)) kHz \(Channel.modeName(mode))"
        addChannelNameField?.stringValue = String(name.prefix(Channel.nameMax))
        if p.contentViewController == nil {
            let vc = NSViewController()
            vc.view = v
            p.contentViewController = vc
        }
        p.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        if let field = addChannelNameField {
            v.window?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
    }

    @IBAction func addChannel(_ sender: Any?) {
        guard var c = pendingChannel else { return }
        let name = (addChannelNameField?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            NSSound.beep()
            return
        }
        c.name = String(name.prefix(Channel.nameMax))
        guard ChannelLibrary.shared.add(c) else {
            NSSound.beep()
            addChannelInfoLabel?.textColor = .systemOrange
            addChannelInfoLabel?.stringValue = "The list is full: at most \(ChannelFile.maxChannels) channels"
            return
        }
        pendingChannel = nil
        lastChannelID = c.id
        addChannelPopover.performClose(nil)
        refreshName()
    }

    @IBAction func cancelAddChannel(_ sender: Any?) {
        pendingChannel = nil
        addChannelPopover.performClose(nil)
    }

    /// "11750", "7878.5"
    private static func khz(_ hz: Int) -> String {
        let k = Double(hz) / 1000
        if hz % 1000 == 0 { return String(format: "%.0f", k) }
        if hz % 100 == 0 { return String(format: "%.1f", k) }
        if hz % 10 == 0 { return String(format: "%.2f", k) }
        return String(format: "%.3f", k)
    }

    // MARK: Scan options

    private lazy var scanOptionsPopover: NSPopover = {
        let p = NSPopover()
        p.behavior = .transient
        return p
    }()

    @IBAction func showScanOptions(_ sender: NSButton) {
        let p = scanOptionsPopover
        if p.isShown { p.performClose(nil); return }
        guard let v = scanOptionsView else { return }
        if p.contentViewController == nil {
            let vc = NSViewController()
            vc.view = v
            p.contentViewController = vc
        }
        syncScanOptions()
        p.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    private func fillScanOptions() {
        func fill(_ p: NSPopUpButton?, _ titles: [String], _ tip: String) {
            guard let p else { return }
            p.removeAllItems()
            p.addItems(withTitles: titles)
            p.toolTip = tip
        }
        fill(channelsPopup, BroadcastScanOptions.channelChoices.map(\.1),
             "The channels looked at: all of the band, those of the EiBi schedule, those it says are on the air now")
        fill(waitPopup, BroadcastScanOptions.waits.map { String(format: "%.1f s", $0) },
             "After moving the dial, before the spectrum is measured: longer finds weaker stations")
        fill(levelPopup, BroadcastScanOptions.levels.map { String(format: "%.0f dB", $0) },
             "How far a carrier must stand over the noise: lower finds weaker stations (and more false stops)")
        fill(audioPopup, BroadcastScanOptions.audios.map { String(format: "%.0f dB", $0) },
             "How far its modulation must stand over the noise: lower finds weaker stations (and more false stops)")
        syncScanOptions()
    }

    private func syncScanOptions() {
        let o = BroadcastScanOptions.saved
        channelsPopup?.selectItem(at: BroadcastScanOptions.channelChoices.firstIndex { $0.0 == o.channels } ?? 0)
        waitPopup?.selectItem(at: BroadcastScanOptions.waits.firstIndex(of: o.wait) ?? 0)
        levelPopup?.selectItem(at: BroadcastScanOptions.levels.firstIndex(of: o.level) ?? 0)
        audioPopup?.selectItem(at: BroadcastScanOptions.audios.firstIndex(of: o.audio) ?? 0)
    }

    @IBAction func scanOptionChanged(_ sender: Any?) {
        var o = BroadcastScanOptions.saved
        if let i = channelsPopup?.indexOfSelectedItem, BroadcastScanOptions.channelChoices.indices.contains(i) {
            o.channels = BroadcastScanOptions.channelChoices[i].0
        }
        if let i = waitPopup?.indexOfSelectedItem, BroadcastScanOptions.waits.indices.contains(i) {
            o.wait = BroadcastScanOptions.waits[i]
        }
        if let i = levelPopup?.indexOfSelectedItem, BroadcastScanOptions.levels.indices.contains(i) {
            o.level = BroadcastScanOptions.levels[i]
        }
        if let i = audioPopup?.indexOfSelectedItem, BroadcastScanOptions.audios.indices.contains(i) {
            o.audio = BroadcastScanOptions.audios[i]
        }
        BroadcastScanOptions.saved = o
        o.apply(to: scan)
    }

    @IBAction func scanDefaults(_ sender: Any?) {
        BroadcastScanOptions.saved = .defaults
        BroadcastScanOptions.defaults.apply(to: scan)
        syncScanOptions()
    }

    @IBAction func previousChannel(_ sender: Any?) { stepChannel(up: false) }

    @IBAction func nextChannel(_ sender: Any?) { stepChannel(up: true) }

    /// The channel stepped to last (two channels can share a frequency).
    private var lastChannelID: UUID?

    /// The next (previous) channel in the CHANNELS list after the one the
    /// radio is on, round; off any channel, the first (last). Frequency,
    /// mode, AGC, PRE and ATT, as CHANNELS.
    private func stepChannel(up: Bool) {
        let list = ChannelLibrary.shared.channels
        guard radio.state.isConnected, let f = radio.frequency, !list.isEmpty else { return }
        let on: (Channel) -> Bool = { abs($0.frequency - f) <= 500 }     // as channel(at:)
        let here = list.firstIndex { $0.id == lastChannelID && on($0) } ?? list.firstIndex(where: on)
        let i: Int
        if let here {
            i = (here + (up ? 1 : list.count - 1)) % list.count
        } else {
            i = up ? 0 : list.count - 1
        }
        let c = list[i]
        lastChannelID = c.id
        if scan.isRunning { scan.stop(nil) }
        holdAMUntil = 0
        ChannelLibrary.shared.tune(c, radio: radio, frequencyOnly: false)
        // On a band change the radio goes back to the band's mode: the
        // channel's again once it has moved.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isShown, self.radio.frequency == c.frequency, self.radio.mode != c.mode else { return }
                self.radio.setMode(c.mode)
            }
        }
        refreshName()
    }

    // MARK: Scan

    @objc private func scanPressed(_ sender: Any?) {
        guard radio.state.isConnected, let f = radio.frequency else { return }
        if !scan.isRunning {
            if radio.mode != .am {
                radio.setMode(.am)
                wantAMFilter = true
            } else if radio.filterEdges.map({ $0.high != Self.amFilter.high }) ?? true {
                wantAMFilter = true
            }
        }
        scan.next(now: Date().timeIntervalSince1970, dial: f)
        holdAMUntil = Date().timeIntervalSince1970 + 3
        startTimer()
        applyAMFilter()
    }

    /// The radio gives each band its own mode: on a band change it goes
    /// back to the band's, so AM is set again after the frequency, and
    /// kept for a while after the scan's last move.
    private var holdAMUntil = 0.0

    private func tune(_ hz: Int) {
        radio.setFrequency(hz)
        holdAMUntil = Date().timeIntervalSince1970 + 3
        keepAM()
        refreshName()
    }

    private func keepAM() {
        guard isShown, Date().timeIntervalSince1970 < holdAMUntil || scan.isRunning, radio.mode != .am else { return }
        radio.setMode(.am)
        wantAMFilter = true
        startTimer()
    }

    /// 5 kHz once the radio is in AM (the filter is per mode).
    /// After a short wait, so the radio has really changed mode and the
    /// filter goes to AM's (each mode has its own).
    private func applyAMFilter() {
        guard isShown, wantAMFilter, radio.mode == .am, radio.canSetFilter else { return }
        wantAMFilter = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isShown, self.radio.mode == .am, self.radio.canSetFilter else { return }
                self.radio.setFilterEdges(Self.amFilter)
            }
        }
    }

    /// The timer runs while the scan does (or the filter waits): the scan
    /// stops and starts again by itself between bands.
    private func syncButton() {
        scanButton?.title = scan.isRunning ? "Stop Scan" : "Scan AM Broadcast"
        if scan.isRunning { startTimer() } else if !wantAMFilter { stopTimer() }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        keepAM()
        applyAMFilter()
        scan.tick(now: Date().timeIntervalSince1970, dial: radio.frequency ?? 0)
        if !scan.isRunning && !wantAMFilter && Date().timeIntervalSince1970 >= holdAMUntil { stopTimer() }
    }

    // MARK: RadioObserver

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected { stop() }
        scanButton?.isEnabled = state.isConnected
        refreshName()
    }

    override func radioDidUpdateFrequency(_ radio: Radio) {
        if radio.frequency != shownFrequency { refreshName() }
    }

    override func radioDidUpdateMode(_ radio: Radio) {
        keepAM()
        applyAMFilter()
    }

    override func radio(_ radio: Radio, didReceive scope: ScopeFrame) {
        scan.frame(scope)
    }
}
