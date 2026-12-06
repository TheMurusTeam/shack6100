import AppKit
import ImageIO
import ShackCore
import UniformTypeIdentifiers
import X6100Kit

/// Context panel of the WEFAX app (receive only), as the radio's WEFAX app
/// of the 1KO125 firmware, with its decoder (X6100Kit WEFAXLib).
///
/// While it is open the radio is in USB-D with DSP off and a 600–2400 Hz
/// filter, scope zoom 4×, the black and white tones (1075 and 1925 Hz)
/// marked on the spectrum; the dial goes 1.5 kHz below the station. On
/// leaving everything goes back. The fax stays until the app quits.
///
/// Saved by itself as a PNG in ~/Pictures/X6100/WEFAX (with Align and Tilt
/// as set): at the stop tone of an Auto RX fax, and when a fax being
/// received is stopped (Stop Auto/Manual RX, leaving the app), if it has
/// at least 15 s of rows. Names as on the radio, in UTC:
/// wefax-YYYYMMDD-HHMMSS[-CALL].png.
///
/// Tilt is remembered per station (country and place of the list), as on
/// the radio: recalled when tuning a station of the list and when an Auto
/// RX fax starts; Auto Slant replaces it with the slant measured on the
/// phasing when there is none, or when it clearly disagrees.
///
/// XIB: WEFAXContextViewController.xib (1004 × 406)
///   - faxFrame:      NSView (a FrameView) where the fax is built in code
///   - stationPopup:  NSPopUpButton → stationChanged(_:)  (filled in code;
///                    each station with "next fax in", kept current)
///   - scheduleButton: NSButton → showSchedule(_:)  (the station's schedule
///                    in a window of its own)
///   - autoButton:    NSButton → autoRX(_:)    (Start / Stop Auto RX)
///   - manualButton:  NSButton → manualRX(_:)  (Start / Stop Manual RX)
///   - clearButton:   NSButton → clearFax(_:)
///   - alignLabel, tiltLabel: NSTextField (Label): "Align +0", "Tilt +0"
///   - alignStepper:  NSStepper → alignChanged(_:)  (±1300, step 8)
///   - tiltStepper:   NSStepper → tiltChanged(_:)   (±400, step 10)
///   - autoSlantCheckbox: NSButton (Check) → autoSlantChanged(_:)
///   - denoisePopup:  NSPopUpButton → denoiseChanged(_:)  (filled in code):
///                    Off, Classic, Post Proc. (Classic, and every saved fax
///                    cleaned by the firmware's network into NAME_pp.png,
///                    WEFAXPostProcessing; the Original / Processed control
///                    on the fax, made in code, shows either)
/// All outlets are optional.
final class WEFAXContextViewController: PanelViewController {
    @IBOutlet weak var faxFrame: NSView?
    @IBOutlet weak var stationPopup: NSPopUpButton?
    @IBOutlet weak var scheduleButton: NSButton?
    @IBOutlet weak var autoButton: NSButton?
    @IBOutlet weak var manualButton: NSButton?
    @IBOutlet weak var clearButton: NSButton?
    @IBOutlet weak var alignLabel: NSTextField?
    @IBOutlet weak var tiltLabel: NSTextField?
    @IBOutlet weak var alignStepper: NSStepper?
    @IBOutlet weak var tiltStepper: NSStepper?
    @IBOutlet weak var autoSlantCheckbox: NSButton?
    @IBOutlet weak var denoisePopup: NSPopUpButton?

    static let radioMode = OperatingMode.usbData
    /// Posted when the radio is tuned to another station of the list, or
    /// off the list (the footer's next broadcast follows it).
    static let stationChanged = Notification.Name("X6100WEFAXStationChanged")
    static let scopeZoom = 4
    /// The two tones (1075, 1925 Hz) with room for the sidebands and for
    /// tuning a little off.
    static let filter = FilterEdges(low: 600, high: 2400)
    /// A dial within this of a station of the list is that station.
    static let stationMatchHz = 1000

    private let fax = FaxView()
    private let statusLabel = NSTextField(labelWithString: "")
    /// Post Proc.: Original / Processed, on the fax (top right) once the
    /// fax on screen has been cleaned.
    private let ppControl = NSSegmentedControl(labels: ["Original", "Processed"], trackingMode: .selectOne,
                                               target: nil, action: nil)
    /// The control's background: on a white fax a segment not chosen
    /// would not show.
    private let ppBacking = NSView()
    private var observers: [NSObjectProtocol] = []
    private var receiver: WEFAXReceiver?
    private var timer: Timer?
    /// The station menu's "next fax in" kept current.
    private var stationTitleTimer: Timer?
    private var zoomBefore: Int?
    private var closed = false
    private let stations: [WEFAXFrequency]

    // Auto RX, as dialog_wefax.c follows it.
    private var generationSeen: UInt32 = 0
    private var confirmedSeen = false {
        // The Auto RX fax is over (or Auto RX stopped): if the radio was
        // tuned to another station meanwhile, its Tilt now.
        didSet { if oldValue, !confirmedSeen { recallStationTilt() } }
    }
    /// The station the Auto RX fax running started on (nil: not one of the
    /// list): its measured slant is for that station only.
    private var faxStationKey: String?
    private var shownMode: WEFAXMode = .idle

    // Tilt memory and Auto Slant (dialog_wefax_slant.inc).
    private var userLocked = false
    private var lastStationKey: String?
    private var lastStationHz: Int?

    /// Rows a fax needs to be saved (15 s).
    static let minSaveRows = 30

    private enum Key {
        static let zoom = "WEFAXZoom"
        static let tilts = "WEFAXTilts"
        static let autoSlant = "WEFAXAutoSlant"
        static let denoise = "WEFAXDenoise"
        static let postProc = "WEFAXPostProc"
        static let align = "WEFAXAlign"
    }

    /// The fax and its Align/Tilt, kept while another app is shown.
    private static var savedFax: FaxView.Saved?
    private static var savedTilt = 0
    private static var savedIsSaved = true
    /// The fax on screen is already in a file (or was cleared).
    private var faxIsSaved = true
    /// The file of the fax on screen and its rows when saved (Post Proc.
    /// shows the cleaned one only on that fax).
    private static var shownFile: (url: URL, rows: Int)?
    /// The cleaned fax on screen, and whether it is the one shown.
    private static var processed: CGImage?
    private static var showsProcessed = true

    override init() {
        let text = Bundle.main.url(forResource: "wefax_stations", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        stations = WEFAXStations.parse(text)
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("Panels are created in code")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let d = UserDefaults.standard
        fillStationPopup()
        if let p = denoisePopup {
            p.removeAllItems()
            p.addItems(withTitles: ["Denoise: Off", "Denoise: Classic", "Denoise: Post Proc."])
            p.selectItem(at: !denoise ? 0 : postProc ? 2 : 1)
            p.toolTip = "Classic: the demodulator made for selective fading, with a light sharpening. "
                + "Post Proc.: Classic, and every saved fax cleaned by the radio's neural network (NAME_pp.png)"
        }
        autoSlantCheckbox?.state = autoSlant ? .on : .off
        autoSlantCheckbox?.toolTip = "Auto RX: the slant measured on the phasing corrects the Tilt when it has none, or a wrong one"
        alignStepper?.minValue = -1300
        alignStepper?.maxValue = 1300
        alignStepper?.increment = 8
        tiltStepper?.minValue = -400
        tiltStepper?.maxValue = 400
        tiltStepper?.increment = 10

        if let f = faxFrame {
            fax.install(in: f)
            statusLabel.font = .systemFont(ofSize: 12)
            statusLabel.textColor = .white
            statusLabel.drawsBackground = true
            statusLabel.backgroundColor = NSColor(calibratedWhite: 0, alpha: 0.6)
            statusLabel.isHidden = true
            f.addSubview(statusLabel, positioned: .above, relativeTo: fax.scrollView)
            ppControl.controlSize = .small
            ppControl.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            ppControl.target = self
            ppControl.action = #selector(ppViewChanged(_:))
            ppControl.appearance = NSAppearance(named: .darkAqua)   // the one not chosen: grey, white text
            ppControl.sizeToFit()
            let pad: CGFloat = 3
            ppBacking.wantsLayer = true
            ppBacking.layer?.backgroundColor = NSColor(calibratedWhite: 0.25, alpha: 0.9).cgColor
            ppBacking.layer?.cornerRadius = 7
            ppBacking.frame = NSRect(x: f.bounds.width - ppControl.frame.width - 2 * pad - 20,
                                     y: f.bounds.height - ppControl.frame.height - 2 * pad - 8,
                                     width: ppControl.frame.width + 2 * pad, height: ppControl.frame.height + 2 * pad)
            ppControl.setFrameOrigin(NSPoint(x: pad, y: pad))
            ppBacking.addSubview(ppControl)
            ppBacking.autoresizingMask = [.minXMargin, .minYMargin]
            ppBacking.isHidden = true
            f.addSubview(ppBacking, positioned: .above, relativeTo: fax.scrollView)
        }
        fax.onOverlayDropped = { [weak self] in self?.overlayDropped() }
        if let saved = Self.savedFax { fax.restore(saved) }
        faxIsSaved = Self.savedIsSaved
        observers.append(NotificationCenter.default.addObserver(forName: WEFAXPostProcessing.progress, object: nil,
                                                                queue: .main) { [weak self] n in
            let v = n.userInfo?["value"] as? Double ?? 0
            MainActor.assumeIsolated { self?.show("Post Proc. \(Int(v * 100))%", for: 2) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: WEFAXPostProcessing.finished, object: nil,
                                                                queue: .main) { [weak self] n in
            let original = n.object as? URL
            let processed = n.userInfo?["processed"] as? URL
            let error = n.userInfo?["error"] as? String
            let seconds = n.userInfo?["seconds"] as? Double ?? 0
            MainActor.assumeIsolated { self?.postProcFinished(original, processed, error, seconds) }
        })
        fax.zoom = zoomIsFull ? .full : .normal
        fax.align = d.integer(forKey: Key.align)
        fax.tilt = Self.savedTilt
        updateAlignTilt()
        if let p = Self.processed, Self.shownFile?.rows == fax.rowCount, faxIsSaved {
            setProcessed(p, show: Self.showsProcessed)
        }

        let receiver = WEFAXReceiver { [weak self] rows in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.received(rows) }
            }
        }
        receiver.denoise = denoise
        self.receiver = receiver
        radio.audio.setSink { samples in receiver.process(samples) }

        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        AppModel.shared.session.enter(mode: Self.radioMode, filter: Self.filter)
        zoomBefore = radio.scopeZoom
        radio.setScopeZoom(Self.scopeZoom)
        frequencyChanged()
        syncButtons()
    }

    override func panelWillClose() {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        timer = nil
        stationTitleTimer?.invalidate()
        stationTitleTimer = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        radio.audio.setSink(nil)
        // A fax being received is saved as it is.
        if receiver?.mode == .manual || (receiver?.mode == .auto && confirmedSeen) { saveFax() }
        receiver?.mode = .idle
        Self.savedIsSaved = faxIsSaved
        Self.savedFax = fax.saved
        Self.savedTilt = fax.tilt
        AppModel.shared.scopeMarkers = []
        WEFAXScheduleWindowController.shared.closeWindow()
        if let z = zoomBefore, z != Self.scopeZoom { radio.setScopeZoom(z) }
        AppModel.shared.session.exit()
    }

    // MARK: Stations

    private func fillStationPopup() {
        guard let p = stationPopup else { return }
        p.autoenablesItems = false
        p.removeAllItems()
        let menu = p.menu ?? NSMenu()
        var country = ""
        for (i, s) in stations.enumerated() {
            if s.country != country {
                if !country.isEmpty { menu.addItem(.separator()) }
                country = s.country
                let header = NSMenuItem(title: country, action: nil, keyEquivalent: "")
                header.isEnabled = false
                header.attributedTitle = NSAttributedString(string: country, attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.secondaryLabelColor])
                menu.addItem(header)
            }
            let item = NSMenuItem(title: stationTitle(s), action: nil, keyEquivalent: "")
            item.tag = i
            item.indentationLevel = 1
            if !s.note.isEmpty { item.toolTip = s.note }
            menu.addItem(item)
        }
        menu.delegate = self
        p.menu = menu
        if stationTitleTimer == nil {
            let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateStationTitles() }
            }
            RunLoop.main.add(t, forMode: .common)
            stationTitleTimer = t
        }
    }

    /// "SVJ4  8105.0 kHz  Athens   next fax in: 12 min" (no schedule: no
    /// time).
    private func stationTitle(_ s: WEFAXFrequency, now: Int = WEFAXBroadcast.utcMinute(Date())) -> String {
        let call = s.call.isEmpty ? "" : "\(s.call)  "
        var title = "\(call)\(Self.khz(s.hz)) kHz  \(s.place)"
        if let i = WEFAXBroadcast.next(in: s.schedule, now: now) {
            let wait = s.schedule[i].wait(now: now)
            title += wait == 0 ? "   next fax: now"
                : wait < 60 ? "   next fax in: \(wait) min"
                : String(format: "   next fax in: %dh%02d", wait / 60, wait % 60)
        }
        return title
    }

    /// The times move on: the titles again (every 30 s, and as the menu
    /// opens).
    private func updateStationTitles() {
        guard let p = stationPopup else { return }
        let now = WEFAXBroadcast.utcMinute(Date())
        for item in p.itemArray where !item.isSeparatorItem && item.isEnabled && stations.indices.contains(item.tag) {
            let t = stationTitle(stations[item.tag], now: now)
            if item.title != t { item.title = t }
        }
    }

    static func khz(_ hz: Int) -> String {
        String(format: "%.1f", Double(hz) / 1000)
    }

    @IBAction func stationChanged(_ sender: NSPopUpButton) {
        guard let i = sender.selectedItem?.tag, stations.indices.contains(i) else { return }
        radio.setFrequency(WEFAX.dialHz(station: stations[i].hz))
    }

    @IBAction func showSchedule(_ sender: Any?) {
        let w = WEFAXScheduleWindowController.shared
        w.station = currentStation
        w.showWindow()
    }

    /// The station of the list the radio is tuned to (within 1 kHz).
    var currentStation: WEFAXFrequency? {
        guard let dial = radio.frequency else { return nil }
        let hz = dial + WEFAX.centerHz
        return stations.min { abs($0.hz - hz) < abs($1.hz - hz) }
            .flatMap { abs($0.hz - hz) <= Self.stationMatchHz ? $0 : nil }
    }

    private func frequencyChanged() {
        if let dial = radio.frequency {
            AppModel.shared.scopeMarkers = [dial + WEFAX.blackHz, dial + WEFAX.whiteHz]
        }
        // The popup shows the station only when tuned exactly to it.
        if let p = stationPopup {
            let exact = radio.frequency.flatMap { dial in
                stations.firstIndex { WEFAX.dialHz(station: $0.hz) == dial }
            }
            if let i = exact, let item = p.itemArray.first(where: { $0.tag == i && $0.isEnabled }) {
                p.select(item)
            } else {
                p.select(nil)
            }
        }
        let station = currentStation
        if station?.hz != lastStationHz {
            lastStationHz = station?.hz
            WEFAXScheduleWindowController.shared.station = station
            NotificationCenter.default.post(name: Self.stationChanged, object: self)
        }
        recallStationTilt()
    }

    // MARK: Receiving

    private func received(_ rows: [[UInt8]]) {
        guard !closed, let receiver else { return }
        // Auto RX: rows belong to a confirmed fax only. Those of a new fax
        // can come before tick() sees it confirmed: the fax on screen is
        // done first (otherwise they would be added to it, and it would be
        // saved and cleaned a second time). Those still on their way when
        // the stop tone ended a fax belong to none.
        if receiver.mode == .auto, !confirmedSeen {
            guard receiver.status.faxConfirmed else { return }
            faxConfirmed()
        }
        guard !rows.isEmpty else { return }
        fax.add(rows)
        faxIsSaved = false
        // Auto RX: a fax as long as the view keeps is saved, and the
        // receiver waits for the next start tone (as the radio).
        if fax.rowCount >= FaxView.maxRows, confirmedSeen, receiver.mode == .auto {
            saveFax()
            show("Fax too long – saved, awaiting the next one", for: nil)
            generationSeen = 0
            confirmedSeen = false
            receiver.mode = .auto
        }
    }

    /// Clears the fax on screen (a new one starts).
    private func clearScreen() {
        fax.clear()
        faxIsSaved = true
    }

    @IBAction func autoRX(_ sender: Any?) {
        guard let receiver else { return }
        switch receiver.mode {
        case .auto:
            // Stop: the picture stays, saved if a fax was coming in.
            receiver.mode = .idle
            show("Auto decoder stopped")
            if confirmedSeen { saveFax() }
            confirmedSeen = false
        case .manual:
            return
        case .idle:
            generationSeen = 0
            confirmedSeen = false
            receiver.mode = .auto
            clearScreen()
            resetAlign()
            show("Awaiting WEFAX header…", for: nil)
        }
        syncButtons()
    }

    @IBAction func manualRX(_ sender: Any?) {
        guard let receiver else { return }
        switch receiver.mode {
        case .manual:
            receiver.mode = .idle
            show("Manual decoder stopped")
            saveFax()
        case .auto:
            return
        case .idle:
            receiver.mode = .manual
            clearScreen()
            show("Manual decoder started")
        }
        syncButtons()
    }

    @IBAction func clearFax(_ sender: Any?) {
        // Not while Auto RX is on: an automatic fax must not be wiped.
        guard receiver?.mode != .auto else { return }
        clearScreen()
    }

    /// One decoder at a time: while one runs the other cannot start.
    private func syncButtons() {
        let mode = receiver?.mode ?? .idle
        shownMode = mode
        autoButton?.title = mode == .auto ? "Stop Auto RX" : "Start Auto RX"
        manualButton?.title = mode == .manual ? "Stop Manual RX" : "Start Manual RX"
        autoButton?.isEnabled = mode != .manual
        manualButton?.isEnabled = mode != .auto
        clearButton?.isEnabled = mode != .auto
    }

    /// Auto RX as dialog_wefax.c follows it: a new start tone, the fax
    /// confirmed, the stop tone; and the slant measured on the phasing.
    private func tick() {
        guard let receiver, !closed else { return }
        let s = receiver.status
        if s.mode != shownMode { syncButtons() }
        if s.mode == .auto {
            if s.startGeneration != generationSeen {
                if confirmedSeen {
                    // A start tone in the middle of a fax: it starts over.
                    saveFax()   // what came before the new start tone
                    clearScreen()
                    if !faxStarted() { show("Fax restarted") }
                }
                generationSeen = s.startGeneration
            }
            if s.faxConfirmed, !confirmedSeen { faxConfirmed() }
            if s.stopDetected {
                // Over: saved, and it stays on screen; Auto RX waits for
                // the next one, which clears it when confirmed.
                show("Fax complete – awaiting the next one", for: nil)
                saveFax()
                generationSeen = 0
                confirmedSeen = false
                receiver.mode = .auto
            }
        }
        if let m = receiver.takeSlant() { slantMeasured(px: m.px, se: m.se) }
    }

    /// An Auto RX fax is confirmed: the one on screen is saved (if it was
    /// not yet) and cleared.
    private func faxConfirmed() {
        confirmedSeen = true
        saveFax()
        clearScreen()
        if !faxStarted() { show("Fax started") }
    }

    // MARK: Align, Tilt, Auto Slant

    @IBAction func alignChanged(_ sender: NSStepper) {
        fax.align = Int(sender.integerValue)
        UserDefaults.standard.set(fax.align, forKey: Key.align)
        updateAlignTilt()
    }

    @IBAction func tiltChanged(_ sender: NSStepper) {
        fax.tilt = Int(sender.integerValue)
        updateAlignTilt()
        // The user's Tilt wins for the rest of an Auto RX fax, and is
        // remembered for the station.
        if receiver?.mode == .auto, confirmedSeen { userLocked = true }
        store(tilt: fax.tilt)
    }

    @IBAction func autoSlantChanged(_ sender: NSButton) {
        autoSlant = sender.state == .on
        show("Auto Slant \(autoSlant ? "ON" : "OFF")")
    }

    @IBAction func denoiseChanged(_ sender: NSPopUpButton) {
        denoise = sender.indexOfSelectedItem >= 1
        postProc = sender.indexOfSelectedItem == 2
        receiver?.denoise = denoise
        show("Denoise \(!denoise ? "OFF" : postProc ? "Post Proc." : "Classic")")
    }

    // MARK: Post Proc.

    /// A fax cleaned (any: it may have been saved before this panel opened).
    private func postProcFinished(_ original: URL?, _ processed: URL?, _ error: String?, _ seconds: Double) {
        guard !closed else { return }
        if let error {
            show("Post Proc. failed: \(error)", for: 8)
            return
        }
        guard let processed else { return }
        show(String(format: "Post Proc. saved: %@ (%.0f s)", processed.lastPathComponent, seconds), for: 8)
        // Shown if the fax on screen is still that one.
        guard let original, let shown = Self.shownFile, shown.url == original, shown.rows == fax.rowCount, faxIsSaved,
              let src = CGImageSourceCreateWithURL(processed as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
        setProcessed(image, show: true)
    }

    private func setProcessed(_ image: CGImage, show: Bool) {
        Self.processed = image
        Self.showsProcessed = show
        ppControl.selectedSegment = show ? 1 : 0
        ppBacking.isHidden = false
        fax.showsOverlay = show
        fax.overlay = image
    }

    @objc private func ppViewChanged(_ sender: NSSegmentedControl) {
        guard Self.processed != nil else { return }
        Self.showsProcessed = sender.selectedSegment == 1
        fax.showsOverlay = Self.showsProcessed
    }

    /// The fax changed (rows, Align, Tilt, Clear): the cleaned one no
    /// longer matches it.
    private func overlayDropped() {
        Self.processed = nil
        ppBacking.isHidden = true
    }

    private func updateAlignTilt() {
        alignLabel?.stringValue = String(format: "Align %+ld", fax.align)
        tiltLabel?.stringValue = String(format: "Tilt %+ld", fax.tilt)
        alignStepper?.integerValue = fax.align
        tiltStepper?.integerValue = fax.tilt
    }

    private func setTilt(_ t: Int) {
        fax.tilt = t
        updateAlignTilt()
    }

    private var tilts: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: Key.tilts) as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Key.tilts) }
    }

    private var autoSlant: Bool {
        get { UserDefaults.standard.object(forKey: Key.autoSlant) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Key.autoSlant) }
    }

    private var denoise: Bool {
        get { UserDefaults.standard.object(forKey: Key.denoise) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Key.denoise) }
    }

    /// Denoise Post Proc. (with denoise on).
    private var postProc: Bool {
        get { UserDefaults.standard.bool(forKey: Key.postProc) }
        set { UserDefaults.standard.set(newValue, forKey: Key.postProc) }
    }

    private func store(tilt: Int) {
        guard let key = currentStation?.stationKey else { return }
        tilts[key] = tilt
    }

    /// Auto RX: the phasing lines the fax up, so a manual Align (set for a
    /// Manual RX fax, or during the last fax) would only move it off: back
    /// to 0 when Auto RX starts and at every new fax (2026-12-06).
    private func resetAlign() {
        guard fax.align != 0 else { return }
        fax.align = 0
        UserDefaults.standard.set(0, forKey: Key.align)
        updateAlignTilt()
    }

    /// Another station of the list: its Tilt (0 without memory); off the
    /// list the Tilt stays. Not while an Auto RX fax runs: the fax keeps
    /// its Tilt, the new station's comes when the fax is over or with the
    /// next one (2026-12-06).
    private func recallStationTilt() {
        guard !(receiver?.mode == .auto && confirmedSeen) else { return }
        let key = currentStation?.stationKey
        guard key != lastStationKey else { return }
        lastStationKey = key
        if let key { setTilt(tilts[key] ?? 0) }
    }

    /// An Auto RX fax started: Align 0, the station's Tilt. True when it
    /// said so.
    private func faxStarted() -> Bool {
        userLocked = false
        resetAlign()
        faxStationKey = currentStation?.stationKey
        lastStationKey = faxStationKey
        guard let key = currentStation?.stationKey else { return false }
        guard let t = tilts[key] else {
            setTilt(0)
            return false
        }
        setTilt(t)
        show(String(format: "Fax started – Tilt %+ld (memory)", t))
        return true
    }

    /// The slant measured on the phasing of an Auto RX fax.
    private func slantMeasured(px: Float, se: Float) {
        let tilt = WEFAX.tilt(slant: px)
        // Measured on the fax of the station it started on: tuned elsewhere
        // since, it is not that station's (and must not be stored for the
        // new one).
        guard currentStation?.stationKey == faxStationKey else { return }
        guard autoSlant, receiver?.mode == .auto, !userLocked else { return }
        let station = currentStation
        if let key = station?.stationKey, let memory = tilts[key],
           Float(abs(tilt - memory)) <= WEFAX.tiltTolerance(se: se) {
            return      // agrees with the memory: kept
        }
        setTilt(tilt)
        store(tilt: tilt)
        show(String(format: "Auto Slant: Tilt %+ld", tilt))
    }

    // MARK: Saving

    static var saveFolder: URL {
        StorageFolders.pictures.appendingPathComponent("WEFAX", isDirectory: true)
    }

    /// The fax on screen in a PNG file, once; off the main thread.
    private func saveFax() {
        guard !faxIsSaved, fax.rowCount >= Self.minSaveRows, let image = fax.image else { return }
        faxIsSaved = true
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let call = (currentStation?.call ?? "").replacingOccurrences(of: "/", with: "-")
        let name = "wefax-\(f.string(from: Date()))\(call.isEmpty ? "" : "-\(call)").png"
        let url = Self.saveFolder.appendingPathComponent(name)
        let rows = fax.rowCount
        let pixels = denoise && postProc ? fax.pixels : nil
        Self.shownFile = (url, rows)
        Self.processed = nil
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var error: String?
            do {
                try FileManager.default.createDirectory(at: Self.saveFolder, withIntermediateDirectories: true)
                if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, image, nil)
                    if !CGImageDestinationFinalize(dest) { error = "cannot write the PNG" }
                } else {
                    error = "cannot create the PNG"
                }
            } catch let e {
                error = e.localizedDescription
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Post Proc.: also with the panel closed (it goes on in
                    // the background).
                    if error == nil, let pixels {
                        WEFAXPostProcessing.shared.enqueue(original: url, gray: pixels, width: WEFAX.width, height: rows)
                    }
                    guard let self, !self.closed else { return }
                    if let error {
                        self.show("Fax save failed: \(error)", for: 8)
                    } else {
                        self.show("Fax saved: \(name)", for: 6)
                    }
                }
            }
        }
    }

    // MARK: Zoom (popup in the footer)

    var zoomIsFull: Bool {
        get { UserDefaults.standard.integer(forKey: Key.zoom) == FaxView.Zoom.full.rawValue }
        set {
            UserDefaults.standard.set(newValue ? FaxView.Zoom.full.rawValue : FaxView.Zoom.normal.rawValue, forKey: Key.zoom)
            fax.zoom = newValue ? .full : .normal
        }
    }

    // MARK: Messages

    private var hideWork: DispatchWorkItem?

    /// A message over the fax, as the radio shows them; nil: until the next.
    private func show(_ text: String, for seconds: Double? = 4) {
        hideWork?.cancel()
        statusLabel.stringValue = " \(text) "
        statusLabel.sizeToFit()
        if let f = faxFrame {
            statusLabel.setFrameOrigin(NSPoint(x: 10, y: f.bounds.height - statusLabel.frame.height - 10))
            statusLabel.autoresizingMask = [.maxXMargin, .minYMargin]
        }
        statusLabel.isHidden = false
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.statusLabel.isHidden = true }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: RadioObserver

    override func radioDidUpdateFrequency(_ radio: Radio) {
        guard !closed else { return }
        frequencyChanged()
    }
}

extension WEFAXContextViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) { updateStationTitles() }
}
