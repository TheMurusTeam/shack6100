import AppKit
import ShackCore
import X6100Kit

/// Context panel of the NAVTEX app (listening only), laid out as DSC: the
/// scope takes the left half of its row (MainWindowController), the
/// bulletins fill the right from the top; under the scope the controls and
/// the text: the plain SITOR-B text as it comes, or the bulletin opened
/// from the list (its header and the text with the radio's colours), with a
/// button back to the plain text.
///
/// The decoder is the 1KO125 firmware's (X6100Kit NAVTEXLib). While it is
/// open the radio is in USB-D with DSP off and a 400–1600 Hz filter, the
/// dial 1 kHz below the channel (tones at 915 and 1085 Hz, marked on the
/// spectrum), scope zoom 4×. Frequency list and scan as on the radio; the
/// dial stays free (a change by hand stops the scan).
///
/// Bulletins: ~/Library/Application Support/X6100/NAVTEX, one file each,
/// the radio's format (files from its /mnt/navtex can be put there).
///
/// XIB: NAVTEXContextViewController.xib (1004 × 564; leave the top left
/// 498 × 158 empty: the scope is there)
///   - frequencyPopup: NSPopUpButton → frequencyChanged(_:) (filled in code)
///   - scanButton:     NSButton → scan(_:) (⌥-click: from the lowest)
///   - waitPopup:      NSPopUpButton → waitChanged(_:) (filled in code)
///   - clearButton:    NSButton → clearText(_:)
///   - textFrame:      NSView where the text / the open bulletin is built
///   - listFrame:      NSView where the bulletins are built
final class NAVTEXContextViewController: PanelViewController {
    @IBOutlet weak var frequencyPopup: NSPopUpButton?
    @IBOutlet weak var scanButton: NSButton?
    @IBOutlet weak var waitPopup: NSPopUpButton?
    @IBOutlet weak var clearButton: NSButton?
    @IBOutlet weak var textFrame: NSView?
    @IBOutlet weak var listFrame: NSView?

    static let radioMode = OperatingMode.usbData
    static let scopeZoom = 4
    /// As DSC: the same tones and keying.
    static let filter = FilterEdges(low: 400, high: 1600)
    /// Plain text kept (characters); the oldest part goes beyond it.
    static let rawMax = 64 * 1024

    private var receiver: NAVTEXReceiver?
    private let assembler = NAVTEXAssembler()
    private let scanner = NAVTEXScan()
    private var store: NAVTEXStore!
    private let list = NAVTEXBulletinList()
    private var zoomBefore: Int?
    private var closed = false
    private var timer: Timer?
    private var lastTick = 0.0

    // Text area
    private let rawScroll = NSScrollView()
    private let rawView = NSTextView()
    private let detailView = NSView()
    private let header = NAVTEXHeaderView()
    private let bodyScroll = NSScrollView()
    private let bodyView = NSTextView()
    private let closeButton = NSButton()
    private let statusLabel = NSTextField(labelWithString: "")
    private var openFile: String?

    private enum Key {
        static let channel = "NAVTEXChannel"
        static let wait = "NAVTEXScanWait"
    }

    /// Kept while another app is shown, until quitting.
    private static var savedRaw = ""
    private static var savedOpen: String?
    private static var scanResume = false
    private static var scanChannel = 0

    static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("X6100/NAVTEX")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        store = NAVTEXStore(folder: Self.folder)
        if let f = textFrame { buildText(in: f) }
        if let f = listFrame { list.install(in: f) }
        list.emptyText = "No NAVTEX bulletins yet"
        list.onOpen = { [weak self] it in self?.open(it) }
        list.menuProvider = { [weak self] it in self?.bulletinMenu(it) }
        list.show(store.items)
        fillFrequencyPopup()
        fillWaitPopup()
        rawAppend(Self.savedRaw, follow: true)
        if let f = Self.savedOpen, let it = store.items.first(where: { $0.file == f }) { open(it) }

        assembler.onBulletin = { [weak self] b in self?.received(b) }
        scanner.waitIndex = min(max(UserDefaults.standard.object(forKey: Key.wait) as? Int ?? 1, 0), NAVTEXScan.waits.count - 1)
        scanner.resume = Self.scanResume
        scanner.tune = { [weak self] hz in self?.tune(hz) }
        scanner.startMeasure = { [weak self] in self?.receiver?.startToneMeasure() }
        scanner.endMeasure = { [weak self] in self?.receiver?.endToneMeasure() }
        scanner.message = { [weak self] m in self?.show(m) }
        scanner.stateChanged = { [weak self] in self?.syncScanButton() }
        syncScanButton()

        let receiver = NAVTEXReceiver { [weak self] e in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(e) }
            }
        }
        self.receiver = receiver
        radio.audio.setSink { samples in receiver.process(samples) }

        AppModel.shared.session.enter(mode: Self.radioMode, filter: Self.filter)
        zoomBefore = radio.scopeZoom
        radio.setScopeZoom(Self.scopeZoom)
        // The last channel used, unless the radio is already on one of the list.
        let saved = UserDefaults.standard.integer(forKey: Key.channel)
        if currentChannel == nil, NAVTEXFrequencies.scanOrder.contains(saved) { tune(saved) }
        updateMarkers()
        syncFrequencyPopup()

        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    override func panelWillClose() {
        guard !closed else { return }
        closed = true
        timer?.invalidate()
        timer = nil
        scanner.stop(nil)
        Self.scanResume = scanner.resume
        radio.audio.setSink(nil)
        assembler.flush()
        Self.savedRaw = rawView.string
        Self.savedOpen = openFile
        AppModel.shared.scopeMarkers = []
        if let z = zoomBefore, z != Self.scopeZoom { radio.setScopeZoom(z) }
        AppModel.shared.session.exit()
    }

    // MARK: Decoder

    private func handle(_ e: NAVTEXEvent) {
        guard !closed else { return }
        scanner.received(e)
        assembler.feed(e)
        if case .character(let c, _) = e, c != 13 {
            rawAppend(String(decoding: [c], as: UTF8.self), follow: nil)
        }
        list.isReceiving = assembler.isActive
    }

    private func tick() {
        guard !closed else { return }
        let now = Date().timeIntervalSince1970
        scanner.tick(now: now, dial: radio.frequency ?? 0)
        if now - lastTick >= 1 {
            lastTick = now
            assembler.tick()
            list.isReceiving = assembler.isActive
        }
    }

    private func received(_ b: NAVTEXBulletin) {
        let item = store.add(b)
        list.show(store.items)
        list.select(openFile)
        if item.file == openFile { open(item) }     // received again: improved
        show(b.isSITOR ? "SITOR-B message" : "NAVTEX \(b.code) – \(b.subject.isEmpty ? "start lost" : b.subject)")
    }

    // MARK: Text

    private func buildText(in f: NSView) {
        NAVTEXStyle.frame(f)
        f.layer?.backgroundColor = NAVTEXStyle.panel.cgColor
        for (scroll, text) in [(rawScroll, rawView), (bodyScroll, bodyView)] {
            scroll.autoresizingMask = [.width, .height]
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.drawsBackground = true
            scroll.backgroundColor = NAVTEXStyle.panel
            scroll.appearance = NSAppearance(named: .darkAqua)
            text.isEditable = false
            text.isSelectable = true
            text.drawsBackground = true
            text.backgroundColor = NAVTEXStyle.panel
            text.textContainerInset = NSSize(width: 8, height: 8)
            text.autoresizingMask = [.width]
            text.font = NAVTEXStyle.textFont
            text.textColor = NAVTEXStyle.text
            scroll.documentView = text
        }
        rawScroll.frame = f.bounds.insetBy(dx: 6, dy: 6)
        rawView.frame = NSRect(origin: .zero, size: rawScroll.contentSize)
        f.addSubview(rawScroll)

        detailView.frame = f.bounds.insetBy(dx: 6, dy: 6)
        detailView.autoresizingMask = [.width, .height]
        let w = detailView.bounds.width, h = detailView.bounds.height
        let hh: CGFloat = 84
        header.frame = NSRect(x: 0, y: h - hh, width: w, height: hh)
        header.autoresizingMask = [.width, .minYMargin]
        detailView.addSubview(header)
        bodyScroll.frame = NSRect(x: 0, y: 0, width: w, height: h - hh - 4)
        bodyView.frame = NSRect(origin: .zero, size: bodyScroll.contentSize)
        detailView.addSubview(bodyScroll)
        closeButton.bezelStyle = .circular
        closeButton.title = ""
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
        closeButton.imagePosition = .imageOnly
        closeButton.frame = NSRect(x: w - 34, y: h - 32, width: 28, height: 28)
        closeButton.autoresizingMask = [.minXMargin, .minYMargin]
        closeButton.target = self
        closeButton.action = #selector(closeBulletin(_:))
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.toolTip = "Back to the SITOR-B text (Esc)"
        closeButton.appearance = NSAppearance(named: .darkAqua)
        detailView.addSubview(closeButton)
        detailView.isHidden = true
        f.addSubview(detailView)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .white
        statusLabel.drawsBackground = true
        statusLabel.backgroundColor = NSColor(calibratedWhite: 0, alpha: 0.65)
        statusLabel.isHidden = true
        f.addSubview(statusLabel)
    }

    /// `follow`: nil keeps to the end only if it was at the end.
    private func rawAppend(_ s: String, follow: Bool?) {
        guard !s.isEmpty, let storage = rawView.textStorage else { return }
        let clip = rawScroll.contentView
        let atEnd = follow ?? (clip.bounds.maxY >= (rawView.frame.height - 30))
        storage.append(NSAttributedString(string: s, attributes: [.font: NAVTEXStyle.textFont,
                                                                    .foregroundColor: NAVTEXStyle.text]))
        if storage.length > Self.rawMax {
            // The oldest lines go: cut at a line end.
            let cut = storage.length - Self.rawMax * 3 / 4
            let ns = storage.string as NSString
            let nl = ns.range(of: "\n", options: [], range: NSRange(location: cut, length: ns.length - cut))
            storage.deleteCharacters(in: NSRange(location: 0, length: nl.location == NSNotFound ? cut : nl.location + 1))
        }
        if atEnd { rawView.scrollToEndOfDocument(nil) }
    }

    @IBAction func clearText(_ sender: Any?) {
        rawView.string = ""
        Self.savedRaw = ""
    }

    // MARK: Bulletins

    private func open(_ it: NAVTEXStore.Item) {
        guard let b = store.bulletin(it) else {
            show("Cannot read \(it.file)")
            return
        }
        openFile = it.file
        header.item = it
        let i = store.items.firstIndex { $0.file == it.file }.map { $0 + 1 } ?? 0
        header.position = "\(i) / \(store.items.count)"
        bodyView.textStorage?.setAttributedString(NAVTEXStyle.body(b))
        bodyView.scrollToBeginningOfDocument(nil)
        rawScroll.isHidden = true
        detailView.isHidden = false
        list.select(it.file)
    }

    @IBAction func closeBulletin(_ sender: Any?) {
        openFile = nil
        detailView.isHidden = true
        rawScroll.isHidden = false
        list.select(nil)
        rawView.scrollToEndOfDocument(nil)
    }

    private func bulletinMenu(_ it: NAVTEXStore.Item) -> NSMenu? {
        let m = NSMenu()
        let o = NSMenuItem(title: "Open", action: #selector(menuOpen(_:)), keyEquivalent: "")
        let f = NSMenuItem(title: "Show in Finder", action: #selector(menuReveal(_:)), keyEquivalent: "")
        let d = NSMenuItem(title: "Move to Trash", action: #selector(menuDelete(_:)), keyEquivalent: "")
        for i in [o, f, d] {
            i.target = self
            i.representedObject = it.file
            m.addItem(i)
        }
        m.insertItem(.separator(), at: 2)
        return m
    }

    private func item(_ sender: NSMenuItem) -> NAVTEXStore.Item? {
        guard let f = sender.representedObject as? String else { return nil }
        return store.items.first { $0.file == f }
    }

    @objc private func menuOpen(_ sender: NSMenuItem) {
        if let it = item(sender) { open(it) }
    }

    @objc private func menuReveal(_ sender: NSMenuItem) {
        if let it = item(sender) { NSWorkspace.shared.activateFileViewerSelecting([store.url(of: it)]) }
    }

    @objc private func menuDelete(_ sender: NSMenuItem) {
        guard let it = item(sender) else { return }
        store.delete(it)
        if openFile == it.file { closeBulletin(nil) }
        list.show(store.items)
        list.select(openFile)
        show("Bulletin moved to the Trash")
    }

    // MARK: Frequency

    /// The channel of the list the radio is on now (dial + 1 kHz).
    private var currentChannel: Int? {
        guard let f = radio.frequency else { return nil }
        let ch = f + Int(NAVTEX.audioCentre)
        return NAVTEXFrequencies.scanOrder.contains(ch) ? ch : nil
    }

    private func fillFrequencyPopup() {
        guard let p = frequencyPopup else { return }
        p.autoenablesItems = false
        p.removeAllItems()
        let menu = p.menu ?? NSMenu()
        let other = NSMenuItem(title: "Not in the list", action: nil, keyEquivalent: "")
        other.tag = 0
        other.isEnabled = false
        menu.addItem(other)
        for g in NAVTEXFrequencies.groups {
            menu.addItem(.separator())
            let h = NSMenuItem(title: g.title, action: nil, keyEquivalent: "")
            h.isEnabled = false
            h.attributedTitle = NSAttributedString(string: g.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: g.section == .stations ? NAVTEXStyle.sitor : NSColor.secondaryLabelColor])
            menu.addItem(h)
            for ch in g.channels {
                let item = NSMenuItem(title: "\(NAVTEXFrequencies.khz(ch.hz)) kHz  \(ch.label)", action: nil, keyEquivalent: "")
                item.tag = ch.hz
                item.indentationLevel = 1
                menu.addItem(item)
            }
        }
        p.menu = menu
        p.toolTip = "NAVTEX and SITOR-B frequencies (the radio's list): USB-D, dial 1 kHz below"
    }

    /// The same frequency is in several places: the first is selected.
    private func syncFrequencyPopup() {
        guard let p = frequencyPopup else { return }
        let ch = currentChannel ?? 0
        if let item = p.itemArray.first(where: { $0.tag == ch && (ch == 0 || $0.isEnabled) }) { p.select(item) }
    }

    @IBAction func frequencyChanged(_ sender: NSPopUpButton) {
        let hz = sender.selectedItem?.tag ?? 0
        guard hz > 0 else { return }
        scanner.stop(nil)
        tune(hz)
        scanner.resume = false
    }

    /// Dial 1 kHz below the channel; a new decoder, what was being
    /// received is closed.
    private func tune(_ hz: Int) {
        assembler.flush()
        receiver?.reset()
        UserDefaults.standard.set(hz, forKey: Key.channel)
        let dial = NAVTEX.dialHz(channel: hz)
        if radio.frequency != dial { radio.setFrequency(dial) }
        if radio.mode != Self.radioMode { radio.setMode(Self.radioMode) }
        updateMarkers()
        syncFrequencyPopup()
    }

    private func updateMarkers() {
        guard let dial = radio.frequency else { return }
        let half = Int(NAVTEX.shift / 2), c = dial + Int(NAVTEX.audioCentre)
        AppModel.shared.scopeMarkers = [c - half, c + half]
    }

    override func radioDidUpdateFrequency(_ radio: Radio) {
        guard !closed else { return }
        updateMarkers()
        syncFrequencyPopup()
    }

    // MARK: Scan

    private func fillWaitPopup() {
        guard let p = waitPopup else { return }
        p.removeAllItems()
        for (i, w) in NAVTEXScan.waits.enumerated() {
            p.addItem(withTitle: String(format: "Wait %.1f s", w))
            p.lastItem?.tag = i
        }
        p.selectItem(withTag: scanner.waitIndex)
        p.toolTip = "Scan: the time the radio needs after a frequency change (relays, audio) before the tones are measured"
    }

    @IBAction func waitChanged(_ sender: NSPopUpButton) {
        scanner.waitIndex = sender.selectedTag()
        UserDefaults.standard.set(scanner.waitIndex, forKey: Key.wait)
    }

    @IBAction func scan(_ sender: Any?) {
        let fromLowest = NSEvent.modifierFlags.contains(.option)
        if scanner.isRunning && !fromLowest {
            scanner.stop("Scan stopped")
            return
        }
        scanner.stop(nil)
        scanner.start(now: Date().timeIntervalSince1970, fromLowest: fromLowest)
        syncScanButton()
    }

    private func syncScanButton() {
        scanButton?.title = scanner.isRunning ? "Stop Scan" : "Scan"
        scanButton?.toolTip = scanner.isRunning ? "Stop the scan"
            : "Scan the list, on from where it stopped; ⌥-click: from the lowest frequency"
        Self.scanResume = scanner.resume
    }

    // MARK: Messages

    private var hideWork: DispatchWorkItem?

    private func show(_ text: String, for seconds: Double = 4) {
        guard let f = textFrame else { return }
        hideWork?.cancel()
        statusLabel.stringValue = " \(text) "
        statusLabel.sizeToFit()
        statusLabel.setFrameOrigin(NSPoint(x: f.bounds.maxX - statusLabel.frame.width - 14, y: 10))
        statusLabel.autoresizingMask = [.minXMargin, .maxYMargin]
        statusLabel.isHidden = false
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.statusLabel.isHidden = true }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
