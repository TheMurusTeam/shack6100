import AppKit
import ShackCore
import Synchronization
import X6100Kit

/// Context panel of the SSTV app. Receive as the radio's SSTV app of the
/// 1KO125 firmware, with its decoder (X6100Kit SSTVLib); transmit the TX
/// canvas with its encoder (mode, TX, level in the footer:
/// SSTVTXBarViewController). While transmitting the receiver gets no audio;
/// the level follows the ALC both ways, as in FT8.
///
/// Layout: the RF scope narrow at the top left (as DSC), the browser of
/// received and TX pictures at the top right; below, the RX canvas on the
/// left (under the scope the signal comes from), the RX controls under it,
/// and the TX canvas on the right (under the browser pictures are dragged
/// from, over the footer's TX button), the editor under it (2026-12-11;
/// TX left and RX right before).
///
/// The radio's mode and filter are left as they are (SSTV is USB, or LSB
/// on the low bands, as the user tunes); the sync (1200 Hz) and white
/// (2300 Hz) tones are marked on the spectrum. Received pictures are saved
/// by themselves (SSTVStorage).
///
/// XIB: SSTVContextViewController.xib (1004 × 564)
///   - txFrame, rxFrame, browserFrame: NSView (FrameView) where the TX
///                       canvas (SSTVTXCanvasView: drop a picture, drag to
///                       move, scroll to zoom), the RX canvas and the
///                       browser are built
///   - autoButton:       NSButton → autoRX(_:)    (Start / Stop Auto RX)
///   - manualButton:     NSButton → manualRX(_:)  (Start / Stop Manual RX)
///   - clearButton:      NSButton → clearRX(_:) (while a picture comes in:
///                       Halt, which ends it there and goes on listening)
///   - RX Options Button (gear) → showRXOptions(_:): a popover with
///     rxOptionsView, a top-level view of the XIB (strong outlet), holding
///     - manualModePopup:  NSPopUpButton → manualModeChosen(_:) (filled in code)
///     - denoisePopup:     NSPopUpButton → denoiseChanged(_:) (filled in code:
///                         Off, Classic, ML, as the radio's Denoise)
///     - garbageCheckbox:  NSButton (Check) → garbageChanged(_:)  (Discard garbage)
///   - Editor, under the TX canvas, right (act on the selected layer):
///     addTextButton → addText(_:), fontButton → showFont(_:),
///     textColorWell → textColorChanged(_:) (text colour),
///     outlineColorWell → outlineColorChanged(_:) (text outline, picture
///     border), outlineWidthPopup → outlineWidthChanged(_:) (filled in code),
///     alignmentControl (3 segments) → alignmentChanged(_:),
///     macroPopup → macroChosen(_:) (No macros, the macros, Save as Macro…,
///     Delete, Restore the radio's; filled in code)
///   - rxOptionsButton:  the RX Options Button, for the layout
/// All outlets are optional.
///
/// Resizing (`layOutFrames`, on the panel's frame changes): two equal
/// columns, the XIB's gaps between them. Left: the RX canvas, and over it
/// the scope (MainWindowController, `scopeColumnGuide`); right: the
/// browser (fixed height, at the top) and the TX canvas. The canvases take
/// the height left; pictures stay whole (fitted). The RX buttons stay
/// under the RX canvas (the gear at its right edge), the editor row under
/// the TX canvas.
final class SSTVContextViewController: PanelViewController {
    @IBOutlet weak var txFrame: NSView?
    @IBOutlet weak var rxFrame: NSView?
    @IBOutlet weak var browserFrame: NSView?
    @IBOutlet weak var autoButton: NSButton?
    @IBOutlet weak var manualButton: NSButton?
    /// The RX options (popover of the gear button): top level in the XIB,
    /// so held here.
    @IBOutlet var rxOptionsView: NSView?
    @IBOutlet weak var manualModePopup: NSPopUpButton?
    @IBOutlet weak var clearButton: NSButton?
    @IBOutlet weak var denoisePopup: NSPopUpButton?
    @IBOutlet weak var garbageCheckbox: NSButton?
    @IBOutlet weak var addTextButton: NSButton?
    @IBOutlet weak var fontButton: NSButton?
    @IBOutlet weak var textColorWell: NSColorWell?
    @IBOutlet weak var outlineColorWell: NSColorWell?
    @IBOutlet weak var outlineWidthPopup: NSPopUpButton?
    @IBOutlet weak var alignmentControl: NSSegmentedControl?
    @IBOutlet weak var macroPopup: NSPopUpButton?
    @IBOutlet weak var rxOptionsButton: NSButton?

    /// The scope beside the browser, the same top and bottom.
    override var scopeGuide: NSView? { browserFrame }
    /// The scope as wide as the RX canvas, above it.
    override var scopeColumnGuide: NSView? { rxFrame }

    /// The XIB's layout, measured once (see the type's comment).
    private struct Layout {
        var columnGap: CGFloat        // RX ↔ TX canvases
        var rowGap: CGFloat           // browser ↔ TX canvas
        var browserTop: CGFloat       // panel top ↔ browser top
        var browserHeight: CGFloat
        var canvasBottom: CGFloat
        var rxButtons: [(NSView, CGFloat)]   // offset from the RX canvas' left edge
        var gearRight: CGFloat               // RX canvas right edge ↔ gear right edge
        var editor: [(NSView, CGFloat)]      // offset from the TX canvas' left edge
    }
    private var xibLayout: Layout?

    private let canvas = SSTVCanvasView()
    let txCanvas = SSTVTXCanvasView()
    private let browser = SSTVBrowserView()
    private let statusLabel = NSTextField(labelWithString: "")
    private var receiver: SSTVReceiver?
    private var pictures: [Int: SSTVPicture] = [:]
    private var currentID: Int?
    private var oldID: Int?
    /// Pictures dropped with Discard Old / New: not saved, even when their
    /// decode was already running.
    private var discardedIDs: Set<Int> = []
    private var closed = false
    private var observers: [NSObjectProtocol] = []

    /// The last picture, shown again when coming back to the app.
    private static var lastPicture: SSTVPicture?

    private enum Key {
        static let denoise = "SSTVDenoise"            // Bool, before ML: Off / Classic
        static let denoiseMode = "SSTVDenoiseMode"
        static let discardGarbage = "SSTVDiscardGarbage"
        static let manualMode = "SSTVManualMode"
        static let txMode = "SSTVTXMode"
        static let background = "SSTVTXBackground"
    }

    /// The TX mode: the canvas takes its size (Robot 8 is drawn at 320 ×
    /// 240 and scaled by the encoder, as the radio does).
    var txMode: SSTVMode {
        get {
            let name = UserDefaults.standard.string(forKey: Key.txMode)
            return SSTVMode.transmit.first { $0.name == name } ?? SSTVMode.transmit[4]
        }
        set {
            UserDefaults.standard.set(newValue.name, forKey: Key.txMode)
            txCanvas.canvasSize = Self.canvasSize(newValue)
            txCanvas.grayscale = newValue.isMonochrome
            txCanvas.needsDisplay = true                   // {MODE}
        }
    }

    static func canvasSize(_ m: SSTVMode) -> NSSize {
        NSSize(width: 320, height: m.height == 120 ? 240 : m.height)
    }

    /// The other station's call and the report, for {CALL} and {RST} (set
    /// in the footer).
    var dxCall = SSTVContextViewController.savedDXCall {
        didSet { Self.savedDXCall = dxCall; txCanvas.changed(undoable: false) }
    }
    var rst = UserDefaults.standard.string(forKey: "SSTVRST") ?? "" {
        didSet { UserDefaults.standard.set(rst, forKey: "SSTVRST"); txCanvas.changed(undoable: false) }
    }
    private static var savedDXCall = ""

    /// Placeholders as drawn: an empty call shows as <CALL>.
    private func placeholders(sending: Bool) -> SSTVPlaceholders {
        let st = radio.station
        return SSTVPlaceholders(myCall: st?.callsign ?? "", myName: st?.name ?? "", myQTH: st?.qth ?? "",
                                myLocator: st?.locator ?? "",
                                call: dxCall.isEmpty && !sending ? "<CALL>" : dxCall.uppercased(),
                                rst: rst, mode: txMode.name)
    }

    var hasPicture: Bool {
        txCanvas.composition.background != nil || !txCanvas.composition.data.layers.isEmpty
    }

    /// The receiver gets no audio while transmitting.
    private final class RXGate: Sendable {
        let paused = Mutex<Bool>(false)
    }

    private let rxGate = RXGate()

    /// The TX picture, kept between launches (Application Support).
    private static var savedComposition: SSTVCompositionData?
    private static var compositionFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("X6100/SSTVTX.json")
    }

    // ALC loop (as FTx).
    private var alcOffset = 0.0
    private var lastCorrection = 0.0
    private var signalStart = 0.0
    private var sending = false { didSet { syncSendProgress() } }
    private var sendTimer: Timer?
    private var sendingMode = SSTVMode.transmit[0]

    /// The radio's Denoise: Off, Classic (the default), ML.
    private var denoise: SSTVDenoise {
        get {
            let d = UserDefaults.standard
            if let v = d.object(forKey: Key.denoiseMode) as? Int, let m = SSTVDenoise(rawValue: v) { return m }
            return d.object(forKey: Key.denoise) as? Bool == false ? .off : .classic
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.denoiseMode) }
    }

    /// Off by default, as on the radio.
    private var discardGarbage: Bool {
        get { UserDefaults.standard.bool(forKey: Key.discardGarbage) }
        set { UserDefaults.standard.set(newValue, forKey: Key.discardGarbage) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let tx = txFrame?.frame, let rx = rxFrame?.frame, let br = browserFrame?.frame {
            let editor: [NSView?] = [addTextButton, fontButton, textColorWell, outlineColorWell,
                                     outlineWidthPopup, alignmentControl, macroPopup]
            xibLayout = Layout(columnGap: tx.minX - rx.maxX, rowGap: br.minY - tx.maxY,
                               browserTop: view.bounds.height - br.maxY, browserHeight: br.height,
                               canvasBottom: tx.minY,
                               rxButtons: [autoButton, manualButton, clearButton].compactMap { b in
                                   b.map { ($0 as NSView, $0.frame.minX - rx.minX) }
                               },
                               gearRight: rx.maxX - (rxOptionsButton?.frame.maxX ?? rx.maxX),
                               editor: editor.compactMap { v in v.map { ($0, $0.frame.minX - tx.minX) } })
            view.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(layOutFrames),
                                                   name: NSView.frameDidChangeNotification, object: view)
        }
        if let f = rxFrame {
            canvas.frame = f.bounds.insetBy(dx: 4, dy: 4)
            canvas.autoresizingMask = [.width, .height]
            canvas.emptyText = "Start Auto RX to receive SSTV pictures"
            f.addSubview(canvas)
            canvas.onDiscardOld = { [weak self] in if let id = self?.oldID { self?.discardPicture(id) } }
            canvas.onDiscardNew = { [weak self] in if let id = self?.currentID { self?.discardPicture(id) } }
            statusLabel.font = .systemFont(ofSize: 11)
            statusLabel.textColor = .white
            statusLabel.drawsBackground = true
            statusLabel.backgroundColor = NSColor(calibratedWhite: 0, alpha: 0.6)
            statusLabel.isHidden = true
            f.addSubview(statusLabel, positioned: .above, relativeTo: canvas)
        }
        if let f = browserFrame {
            browser.frame = f.bounds.insetBy(dx: 6, dy: 4)
            browser.autoresizingMask = [.width, .height]
            f.addSubview(browser)
        }
        if let f = txFrame {
            txCanvas.frame = f.bounds.insetBy(dx: 4, dy: 4)
            txCanvas.autoresizingMask = [.width, .height]
            txCanvas.canvasSize = Self.canvasSize(txMode)
            txCanvas.grayscale = txMode.isMonochrome
            f.addSubview(txCanvas)
        }
        restoreComposition()
        txCanvas.onChange = { [weak self] in self?.storeComposition() }
        txCanvas.onSelect = { [weak self] l in
            self?.syncEditor(l)
            self?.fillMacroPopup()                        // undo, Delete enabled
        }
        txCanvas.composition.resolve = { [weak self] t in self?.placeholders(sending: false).resolve(t) ?? t }
        setUpEditor()
        macros = SSTVMacros.load()
        fillMacroPopup()
        if let p = manualModePopup {
            p.removeAllItems()
            p.addItem(withTitle: "Autodetect")
            p.lastItem?.tag = -1
            for (i, m) in SSTVMode.receive.enumerated() {
                p.addItem(withTitle: m.name)
                p.lastItem?.tag = i
            }
            p.selectItem(withTag: UserDefaults.standard.object(forKey: Key.manualMode) as? Int ?? -1)
            p.toolTip = "Manual RX: the mode of the picture, or Autodetect"
        }
        if let p = denoisePopup {
            p.removeAllItems()
            p.addItems(withTitles: ["Denoise: Off", "Denoise: Classic", "Denoise: ML"])
            p.selectItem(at: denoise.rawValue)
            p.toolTip = "Classic: the radio's denoiser, on the picture shown only (the file is the picture as received). "
                + "ML: the radio's neural denoiser on a noisy picture, saved also as NAME_dn.png"
        }
        garbageCheckbox?.state = discardGarbage ? .on : .off
        garbageCheckbox?.toolTip = "Pictures the radio's garbage model calls unusable go to the Garbage folder, not denoised (as on the radio)"

        if let p = Self.lastPicture {
            pictures[p.id] = p
            canvas.picture = p
        }
        observers.append(NotificationCenter.default.addObserver(forName: SSTVStorage.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.browser.reload() }
        })
        browser.reload()

        let receiver = SSTVReceiver { [weak self] event in
            // Saved even if the panel is gone (Stop decodes what came in).
            if case .finished(let id, let image?) = event {
                DispatchQueue.main.async {
                    // Not a picture dropped with Discard Old / New.
                    if MainActor.assumeIsolated({ self?.discardedIDs.contains(id) ?? false }) { return }
                    SSTVStorage.save(image) { name in
                        MainActor.assumeIsolated { self?.saved(name, garbage: image.isGarbage, id: id) }
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(event) }
            }
        }
        if SSTVNeuralDenoiser.modelURL == nil {
            SSTVNeuralDenoiser.modelURL = Bundle.main.url(forResource: "sstv_dnn", withExtension: "bin")
        }
        receiver.denoise = denoise
        // LSB-D on 80 and 40 m, USB-D above, 1000–2500 Hz, NR, NB and notch off while it
        // is open.
        AppModel.shared.session.enter(.sstv)
        receiver.discardGarbage = discardGarbage
        self.receiver = receiver
        let gate = rxGate
        radio.audio.setSink { samples in
            if gate.paused.withLock({ $0 }) { return }
            receiver.process(samples)
        }
        updateMarkers()
        syncButtons()
    }

    /// Two equal columns for the panel's current size (see the type's
    /// comment).
    @objc private func layOutFrames() {
        guard let l = xibLayout, let tx = txFrame, let rx = rxFrame, let br = browserFrame else { return }
        let b = view.bounds
        let half = ((b.width - l.columnGap) / 2).rounded(.down)
        let rightX = b.width - half
        let browserY = b.height - l.browserTop - l.browserHeight
        br.frame = NSRect(x: rightX, y: browserY, width: half, height: l.browserHeight)
        let canvasHeight = browserY - l.rowGap - l.canvasBottom
        rx.frame = NSRect(x: 0, y: l.canvasBottom, width: half, height: canvasHeight)
        tx.frame = NSRect(x: rightX, y: l.canvasBottom, width: half, height: canvasHeight)
        for (v, dx) in l.rxButtons { v.setFrameOrigin(NSPoint(x: dx, y: v.frame.minY)) }
        for (v, dx) in l.editor { v.setFrameOrigin(NSPoint(x: rightX + dx, y: v.frame.minY)) }
        if let g = rxOptionsButton {
            g.setFrameOrigin(NSPoint(x: rx.frame.maxX - l.gearRight - g.frame.width, y: g.frame.minY))
        }
        canvas.needsDisplay = true
        txCanvas.needsDisplay = true
    }

    override func panelWillClose() {
        guard !closed else { return }
        closed = true
        AppModel.shared.session.exit()
        if rxOptionsPopover.isShown { rxOptionsPopover.close() }
        radio.audio.setSink(nil)
        if sending { radio.stopTransmit() }
        sendTimer?.invalidate()
        sendTimer = nil
        receiver?.stop()
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        if let id = currentID ?? Self.lastPicture?.id, let p = pictures[id] { Self.lastPicture = p }
        AppModel.shared.scopeMarkers = []
    }

    // MARK: Controls

    @IBAction func autoRX(_ sender: Any?) {
        guard let receiver else { return }
        switch receiver.mode {
        case .auto:
            receiver.stop()
            show("Auto RX stopped")
        case .manual:
            return
        case .idle:
            receiver.startAuto()
            show("Auto RX: listening for a VIS header…", for: nil)
        }
        syncButtons(after: 0.1)
    }

    @IBAction func manualRX(_ sender: Any?) {
        guard let receiver else { return }
        switch receiver.mode {
        case .manual:
            receiver.stop()
            show("Manual RX stopped")
        case .auto:
            return
        case .idle:
            let tag = manualModePopup?.selectedTag() ?? -1
            let mode = SSTVMode.receive.indices.contains(tag) ? SSTVMode.receive[tag] : nil
            receiver.startManual(mode: mode)
            show(mode.map { "Manual RX: \($0.name)…" } ?? "Manual RX: looking for line syncs…", for: nil)
        }
        syncButtons(after: 0.1)
    }

    @IBAction func manualModeChosen(_ sender: NSPopUpButton) {
        UserDefaults.standard.set(sender.selectedTag(), forKey: Key.manualMode)
    }

    @IBAction func clearRX(_ sender: Any?) {
        if let receiver, receiver.mode != .idle {
            // Halt: the picture coming in ends here (decoded, saved).
            guard receiver.isReceivingPicture else { return }
            receiver.haltPicture()
            show("Halted", for: 3)
            syncButtons(after: 0.2)
            return
        }
        canvas.picture = nil
        canvas.oldPicture = nil
        Self.lastPicture = nil
    }

    private lazy var rxOptionsPopover: NSPopover = {
        let p = NSPopover()
        p.behavior = .transient                 // closes on a click outside
        return p
    }()

    /// The gear under the RX canvas: Manual RX mode, denoise, garbage.
    @IBAction func showRXOptions(_ sender: NSButton) {
        let p = rxOptionsPopover
        if p.isShown { p.performClose(nil); return }
        guard let v = rxOptionsView else { return }
        if p.contentViewController == nil {
            let vc = NSViewController()
            vc.view = v
            p.contentViewController = vc
        }
        // Above the gear (in its superview, not flipped: maxY is the top).
        if let sv = sender.superview, !sv.isFlipped {
            p.show(relativeTo: sender.frame, of: sv, preferredEdge: .maxY)
        } else {
            p.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }

    @IBAction func garbageChanged(_ sender: NSButton) {
        discardGarbage = sender.state == .on
        receiver?.discardGarbage = discardGarbage
    }

    @IBAction func denoiseChanged(_ sender: NSPopUpButton) {
        denoise = SSTVDenoise(rawValue: sender.indexOfSelectedItem) ?? .classic
        receiver?.denoise = denoise
    }

    private func syncButtons(after delay: Double = 0) {
        guard delay == 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.syncButtons() }
            }
            return
        }
        let mode = receiver?.mode ?? .idle
        let isAuto = mode == .auto
        let isManual: Bool
        if case .manual = mode { isManual = true } else { isManual = false }
        autoButton?.title = isAuto ? "Stop Auto RX" : "Start Auto RX"
        manualButton?.title = isManual ? "Stop Manual RX" : "Start Manual RX"
        autoButton?.isEnabled = !isManual
        manualButton?.isEnabled = !isAuto
        manualModePopup?.isEnabled = !isManual && !isAuto
        let receiving = mode != .idle && (receiver?.isReceivingPicture ?? false)
        clearButton?.title = mode == .idle ? "Clear" : "Halt"
        clearButton?.isEnabled = mode == .idle || receiving
        clearButton?.toolTip = mode == .idle ? "Clear the RX picture"
            : "End the picture coming in now (decoded as far as it got); Auto RX goes on listening"
        
    }

    // MARK: Events

    private func handle(_ e: SSTVEvent) {
        guard !closed else { return }
        switch e {
        case .started(let id, let mode, let off):
            let p = SSTVPicture(id: id, mode: mode)
            p.showsQuality = receiver?.mode == .auto      // as the radio: Auto RX only
            // Only the pictures on the canvas are kept (they are saved as
            // PNG): Auto RX can run for hours.
            pictures = pictures.filter { $0.key == oldID }
            pictures[id] = p
            currentID = id
            canvas.picture = p
            let offText = abs(off) >= 5 ? String(format: ", %+.0f Hz off", off) : ""
            show("Receiving \(mode.name)\(offText)", for: nil)
            syncButtons()
        case .restarted(let old, let new, let mode):
            let p = SSTVPicture(id: new, mode: mode)
            p.showsQuality = receiver?.mode == .auto
            pictures = pictures.filter { $0.key == old }
            pictures[new] = p
            oldID = old
            currentID = new
            canvas.oldPicture = pictures[old]
            canvas.picture = p
            canvas.window?.invalidateCursorRects(for: canvas)
            show("New \(mode.name) picture: the old one goes on in the corner", for: nil)
        case .promoted(let id):
            // NEW PIC over first: it is decoded and saved, OLD PIC is the
            // picture again (as on the radio).
            guard id == oldID else { return }
            endSplit(keeping: id)
            if let p = pictures[id] { show("Receiving \(p.mode.name)  \(Int(p.progress * 100))%", for: nil) }
        case .rows(let id, let rows):
            guard let p = pictures[id] else { return }
            p.add(rows)
            canvas.refresh()
            if id == currentID, !p.isFinal {
                show("Receiving \(p.mode.name)  \(Int(p.progress * 100))%", for: nil)
            }
        case .decoding(let id):
            pictures[id]?.showsQuality = false
            canvas.refresh()
            if id == currentID { show("Decoding…", for: nil) }
        case .finished(let id, let image):
            if let image { pictures[id]?.finish(image) } else if id == currentID { show("Nothing could be decoded") }
            canvas.refresh()
            if id == oldID {
                // The old picture is done and saved: the split ends.
                oldID = nil
                canvas.oldPicture = nil
                pictures[id] = nil
            }
            syncButtons()
        case .unsupported(let vis):
            show("SSTV mode not supported (VIS \(vis))")
        case .noSignal:
            show("No SSTV picture found")
        }
    }

    /// Discard Old / Discard New: the picture goes at once, whatever the
    /// receiver is doing with it (coming in, being decoded): it is not
    /// saved. The other one stays as the picture.
    private func discardPicture(_ id: Int) {
        guard id == oldID || id == currentID, let other = id == oldID ? currentID : oldID else { return }
        discardedIDs.insert(id)
        receiver?.discard(id: id)
        pictures[id] = nil
        endSplit(keeping: other)
        let name = pictures[other]?.mode.name ?? ""
        show(pictures[other]?.isFinal == false ? "Picture discarded; receiving \(name)" : "Picture discarded", for: 4)
        syncButtons(after: 0.2)
    }

    /// The split ends: `id` alone on the canvas.
    private func endSplit(keeping id: Int) {
        oldID = nil
        currentID = id
        canvas.oldPicture = nil
        canvas.picture = pictures[id]
        canvas.window?.invalidateCursorRects(for: canvas)
    }

    private func saved(_ name: String?, garbage: Bool = false, id: Int) {
        guard !closed else { return }
        if let name {
            let folder = garbage ? SSTVStorage.garbageFolder : SSTVStorage.receivedFolder
            pictures[id]?.savedURL = folder.appendingPathComponent(name)
        }
        if garbage {
            show(name.map { "Garbage: \($0) went to the Garbage folder" } ?? "Garbage, not saved", for: 6)
        } else {
            show(name.map { "Saved: \($0)" } ?? "Picture not saved", for: 6)
        }
        // Auto RX goes on listening.
        if receiver?.mode == .auto { DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.receiver?.mode == .auto, self.oldID == nil,
                      self.pictures[self.currentID ?? -1]?.isFinal ?? true else { return }
                self.show("Auto RX: listening for a VIS header…", for: nil)
            }
        } }
    }

    // MARK: Transmit

    /// Sends the TX canvas in the TX mode. Returns why it cannot, or nil.
    func transmit() -> String? {
        guard hasPicture else { return "No TX picture: drop one on the TX canvas" }
        txCanvas.window?.makeFirstResponder(txCanvas)     // a text being typed ends
        let texts = txCanvas.composition.data.layers.filter { $0.kind == .text }.map { $0.text.uppercased() }
        if dxCall.isEmpty, texts.contains(where: { $0.contains("{CALL}") }) { return "DX call missing" }
        if (radio.station?.callsign ?? "").isEmpty, texts.contains(where: { $0.contains("{MYCALL}") }) {
            return "Your call is not set on the radio"
        }
        if rst.isEmpty, texts.contains(where: { $0.contains("{RST}") }) { return "Report missing" }
        guard radio.canTransmit, !radio.transmitRequested else { return "Cannot transmit now" }
        let size = Self.canvasSize(txMode)
        let shown = txCanvas.composition.resolve
        let onAir = placeholders(sending: true)
        txCanvas.composition.resolve = { onAir.resolve($0) }
        defer { txCanvas.composition.resolve = shown }
        guard let pic = txCanvas.composition.render(width: Int(size.width), height: Int(size.height)),
              var samples = SSTVEncoder.encode(rgb: pic.rgb, width: Int(size.width), height: Int(size.height),
                                               mode: txMode, sampleRate: Int(radio.transmitSampleRate))
        else { return "Cannot encode the picture" }
        let gain = model.transmitLevelGain()
        if gain < 0.999 { samples = samples.map { Int16((Double($0) * gain).rounded()) } }
        rxGate.paused.withLock { $0 = true }
        alcOffset = 0
        lastCorrection = 0
        signalStart = Date().timeIntervalSince1970 + 0.5
        sendingMode = txMode
        sending = true
        radio.startTransmit(.audio(samples))
        guard radio.transmitRequested else {
            sending = false
            rxGate.paused.withLock { $0 = false }
            return "Transmit refused"
        }
        show("Sending \(txMode.name)", for: nil)
        return nil
    }

    /// The TX canvas's line on the row going out: the picture from the end
    /// of the VIS (0.91 s) to the end, rows evenly in time.
    private func syncSendProgress() {
        guard sending else {
            sendTimer?.invalidate()
            sendTimer = nil
            txCanvas.sendProgress = nil
            return
        }
        guard sendTimer == nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.sending else { return }
                let vis = 0.91
                let picture = max(SSTVEncoder.seconds(self.sendingMode) - vis, 1)
                let t = Date().timeIntervalSince1970 - self.signalStart - vis
                self.txCanvas.sendProgress = min(max(t / picture, 0), 1)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        sendTimer = t
        txCanvas.sendProgress = 0
    }

    override func radioDidUpdateTransmit(_ radio: Radio) {
        guard sending, !radio.transmitRequested else { return }
        sending = false
        rxGate.paused.withLock { $0 = false }
        // The ALC's correction goes to the level, for the next time.
        if alcOffset != 0 {
            model.digitalLevelDB = min(max(model.digitalLevelDB + alcOffset, AppModel.digitalLevelRange.lowerBound),
                                       AppModel.digitalLevelRange.upperBound)
        }
        show("Sent")
    }

    /// The ALC loop of FTx, both ways: above 0.5 down by the firmware's
    /// formula, at 0 up until it just moves; at most every 0.4 s, after 1 s.
    override func radioDidUpdateTXMeter(_ radio: Radio) {
        guard sending, let m = radio.txMeter, m.isTransmitting else { return }
        let now = Date().timeIntervalSince1970
        guard now >= signalStart + 1, now >= lastCorrection + 0.4 else { return }
        let alc = min(m.alc, 10.5)
        var offset = alcOffset
        if alc > 0.5 {
            offset += (log10(log10(11.1 - alc)) * 20 - 0.38) * 0.4
        } else if alc < 0.15 {
            offset += alc < 0.05 ? 1.5 : 0.5
        } else {
            return
        }
        let range = AppModel.digitalLevelRange
        offset = min(max(offset, range.lowerBound - model.digitalLevelDB), range.upperBound - model.digitalLevelDB)
        guard offset != alcOffset else { return }
        lastCorrection = now
        alcOffset = offset
        model.setTransmitALC(dB: alcOffset)
    }

    // MARK: TX picture kept

    private var saveWork: DispatchWorkItem?

    /// Kept in memory, and on disk half a second after the last change.
    private func storeComposition() {
        let data = txCanvas.composition.data
        Self.savedComposition = data
        saveWork?.cancel()
        let work = DispatchWorkItem {
            guard let url = Self.compositionFile, let json = try? JSONEncoder().encode(data) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? json.write(to: url, options: .atomic)
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func restoreComposition() {
        if let d = Self.savedComposition {
            txCanvas.composition.data = d
        } else if let url = Self.compositionFile, let json = try? Data(contentsOf: url),
                  let d = try? JSONDecoder().decode(SSTVCompositionData.self, from: json) {
            txCanvas.composition.data = d
        } else if let path = UserDefaults.standard.string(forKey: Key.background) {
            // The background of the first version.
            txCanvas.composition.setBackground(URL(fileURLWithPath: path))
        }
        txCanvas.changed(undoable: false)
    }

    // MARK: Editor controls

    private static let outlineWidths = [0.0, 1, 2, 3, 4, 6]

    private func setUpEditor() {
        if let p = outlineWidthPopup {
            p.removeAllItems()
            for w in Self.outlineWidths {
                p.addItem(withTitle: w == 0 ? "No outline" : "\(Int(w)) px")
                p.lastItem?.tag = Int(w)
            }
            p.toolTip = "Text outline, picture border"
        }
        addTextButton?.toolTip = "Add a text (double-click a text to edit it)"
        fontButton?.toolTip = "Font of the selected text"
        textColorWell?.toolTip = "Colour of the selected text"
        outlineColorWell?.toolTip = "Outline of the selected text, border of the selected picture"
        alignmentControl?.toolTip = "Alignment of the selected text"
        for (i, name) in ["text.alignleft", "text.aligncenter", "text.alignright"].enumerated() {
            if let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
                alignmentControl?.setImage(img, forSegment: i)
                alignmentControl?.setLabel("", forSegment: i)
            }
        }
        syncEditor(nil)
    }

    private func syncEditor(_ l: SSTVLayer?) {
        let text = l?.kind == .text
        fontButton?.isEnabled = text
        textColorWell?.isEnabled = text
        alignmentControl?.isEnabled = text
        outlineColorWell?.isEnabled = l != nil
        outlineWidthPopup?.isEnabled = l != nil
        guard let l else { return }
        if text {
            textColorWell?.color = l.color.ns
            alignmentControl?.selectedSegment = l.alignment
        }
        outlineColorWell?.color = l.outlineColor.ns
        outlineWidthPopup?.selectItem(withTag: Int(l.outlineWidth.rounded()))
    }

    @IBAction func addText(_ sender: Any?) {
        txCanvas.addText(sender)
    }

    @IBAction func showFont(_ sender: Any?) {
        txCanvas.showFontPanel()
    }

    @IBAction func textColorChanged(_ sender: NSColorWell) {
        txCanvas.updateSelected(coalesce: true) { $0.color = SSTVColor(sender.color) }
    }

    @IBAction func outlineColorChanged(_ sender: NSColorWell) {
        txCanvas.updateSelected(coalesce: true) { $0.outlineColor = SSTVColor(sender.color) }
    }

    @IBAction func outlineWidthChanged(_ sender: NSPopUpButton) {
        let w = Double(sender.selectedTag())
        txCanvas.updateSelected { $0.outlineWidth = w }
    }

    @IBAction func alignmentChanged(_ sender: NSSegmentedControl) {
        let a = sender.selectedSegment
        txCanvas.updateSelected { $0.alignment = a }
    }

    // MARK: Macros

    private var macros: [SSTVMacro] = []

    private enum MacroTag {
        static let none = -1, save = -2, delete = -3, restore = -4
    }

    private func fillMacroPopup() {
        guard let p = macroPopup else { return }
        p.removeAllItems()
        p.autoenablesItems = false
        p.addItem(withTitle: "No macros")
        p.lastItem?.tag = MacroTag.none
        p.menu?.addItem(.separator())
        for (i, m) in macros.enumerated() {
            p.addItem(withTitle: m.name)
            p.lastItem?.tag = i
        }
        p.menu?.addItem(.separator())
        p.addItem(withTitle: "Save as Macro…")
        p.lastItem?.tag = MacroTag.save
        let current = txCanvas.composition.data.macroName
        p.addItem(withTitle: current.map { "Delete “\($0)”…" } ?? "Delete Macro…")
        p.lastItem?.tag = MacroTag.delete
        p.lastItem?.isEnabled = current != nil
        p.addItem(withTitle: "Restore the Radio's Macros")
        p.lastItem?.tag = MacroTag.restore
        p.toolTip = "Macros: texts (and a background) for the TX picture. Placeholders: \(SSTVPlaceholders.help)"
        selectCurrentMacro()
    }

    private func selectCurrentMacro() {
        let name = txCanvas.composition.data.macroName
        let i = macros.firstIndex { $0.name == name } ?? MacroTag.none
        macroPopup?.selectItem(withTag: i)
    }

    @IBAction func macroChosen(_ sender: NSPopUpButton) {
        switch sender.selectedTag() {
        case MacroTag.none:
            // The macro's texts go; your own texts and pictures stay.
            txCanvas.edit { d in
                d.layers.removeAll { $0.fromMacro == true }
                d.macroName = nil
            }
        case MacroTag.save: saveMacro()
        case MacroTag.delete: deleteMacro()
        case MacroTag.restore:
            for m in SSTVMacros.radio where !macros.contains(where: { $0.name == m.name }) { macros.append(m) }
            SSTVMacros.save(macros)
        case let i where macros.indices.contains(i):
            load(macros[i])
        default:
            break
        }
        fillMacroPopup()
    }

    /// The macro's texts in place of the previous macro's; the background
    /// too if it was saved with one. Undoable.
    private func load(_ m: SSTVMacro) {
        let h = Double(txCanvas.canvasSize.height)
        txCanvas.edit { d in
            d.layers.removeAll { $0.fromMacro == true }
            for var l in m.layers {
                l.id = UUID()
                l.fromMacro = true
                // Laid out on 320 × 256: kept inside a 240-row canvas.
                if l.y + l.height > h { l.y = max(h - l.height - 4, 0) }
                d.layers.append(l)
            }
            if let bg = m.backgroundPath, FileManager.default.fileExists(atPath: bg) {
                d.backgroundPath = bg
                d.zoom = 1; d.offsetX = 0; d.offsetY = 0
            }
            d.macroName = m.name
        }
    }

    private func saveMacro() {
        let texts = txCanvas.composition.data.layers.filter { $0.kind == .text }
        guard !texts.isEmpty else {
            show("No texts to save: add some with Text +")
            return
        }
        let alert = NSAlert()
        alert.messageText = "Save as Macro"
        alert.informativeText = "The texts of the TX picture, with their place, font and colours. "
            + "Placeholders: \(SSTVPlaceholders.help)"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 50))
        let name = NSTextField(frame: NSRect(x: 0, y: 28, width: 280, height: 22))
        name.placeholderString = "Name"
        name.stringValue = txCanvas.composition.data.macroName ?? ""
        let withBackground = NSButton(checkboxWithTitle: "With the background picture", target: nil, action: nil)
        withBackground.frame = NSRect(x: 0, y: 0, width: 280, height: 20)
        withBackground.state = .off
        withBackground.isEnabled = txCanvas.composition.data.backgroundPath != nil
        box.addSubview(name)
        box.addSubview(withBackground)
        alert.accessoryView = box
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let n = name.stringValue.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        var layers = texts
        for i in layers.indices { layers[i].fromMacro = true }
        let m = SSTVMacro(name: n, layers: layers,
                          backgroundPath: withBackground.state == .on ? txCanvas.composition.data.backgroundPath : nil)
        if let i = macros.firstIndex(where: { $0.name == n }) { macros[i] = m } else { macros.append(m) }
        SSTVMacros.save(macros)
        // The texts on the canvas are now this macro's.
        txCanvas.edit { d in
            for i in d.layers.indices where d.layers[i].kind == .text { d.layers[i].fromMacro = true }
            d.macroName = n
        }
        show("Macro “\(n)” saved")
    }

    private func deleteMacro() {
        guard let n = txCanvas.composition.data.macroName, let i = macros.firstIndex(where: { $0.name == n }) else { return }
        let alert = NSAlert()
        alert.messageText = "Delete the macro “\(n)”?"
        alert.informativeText = "The texts on the TX picture stay."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        macros.remove(at: i)
        SSTVMacros.save(macros)
        txCanvas.edit { d in
            for j in d.layers.indices { d.layers[j].fromMacro = nil }
            d.macroName = nil
        }
    }

    // MARK: Spectrum markers

    /// The sync (1200 Hz) and white (2300 Hz) tones around the dial, on the
    /// side the mode puts them.
    private func updateMarkers() {
        guard let dial = radio.frequency else { return }
        let lower = radio.mode.map { [.lsb, .lsbData, .cwr].contains($0) } ?? false
        let s = lower ? -1 : 1
        AppModel.shared.scopeMarkers = [dial + s * 1200, dial + s * 2300]
    }

    override func radioDidUpdateFrequency(_ radio: Radio) {
        if !closed { updateMarkers() }
    }

    override func radioDidUpdateMode(_ radio: Radio) {
        if !closed { updateMarkers() }
    }

    // MARK: Messages

    private var hideWork: DispatchWorkItem?

    private func show(_ text: String, for seconds: Double? = 4) {
        hideWork?.cancel()
        statusLabel.stringValue = " \(text) "
        statusLabel.sizeToFit()
        if let f = rxFrame {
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
}
