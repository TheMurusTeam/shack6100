import UIKit
import PhotosUI
import ShackCore
import X6100Kit

/// App area of SSTV, laid out as the Mac's: the views of ShackCore's
/// SSTVSession. Top: the scope (over `scopeGuide`, left) and the browser of
/// received and TX pictures (right). Below: the RX canvas on the left
/// (under the scope the signal comes from), the RX controls over it; the
/// TX canvas on the right (the picture as it will be sent, editable; under
/// the browser pictures come from, over the footer's TX button), the
/// editor over it (2026-12-11; TX left and RX right before). Each row of
/// buttons stays within its column. Mode, TX, call, report and level are
/// in the footer (SSTVTXBarViewController).
///
/// Pictures: Documents/SSTV (received), Documents/SSTV/TX (to send),
/// Documents/SSTV/Garbage, visible in the Files app.
///
/// XIB: SSTVContextViewController.xib (File's Owner: SSTVContextViewController)
///   - scopeGuide: the view the scope is laid over (top left)
///   - browserFrame, txFrame, rxFrame: views the browser and the canvases
///     are built in
///   - autoButton → autoRX:, manualButton → manualRX:, clearButton →
///     clearRX: (while a picture comes in: Halt)
///   - optionsButton: UIButton (gear; menu filled in code: Manual RX mode,
///     Denoise, Discard garbage)
///   - ocrButton: UIButton "Callsign OCR" (menu filled in code): the
///     callsigns read on the last picture (SSTVCallsignOCR, the firmware's
///     reader, on the original picture): a picture received and saved (not
///     garbage); a tap on a received picture in the browser; a received
///     picture or one from another app dropped on the TX canvas (not a TX
///     picture); a thumbnail selected on the TX canvas; Read Callsigns in
///     the browser's menu. Disabled while it reads (a picture read before
///     answers at once: results kept in memory); a reading deselects the
///     TX canvas' thumbnail (but one selected to be read). A callsign
///     chosen goes to the DX call.
///   - Over the RX canvas: Start Auto RX and Start Manual RX (180 wide
///     each), Clear; the gear at the frame's right edge.
///   - Over the TX canvas (2026-12-11): callField (DX call, {CALL}) on the
///     left and macroButton (menu filled in code: No macros, the macros,
///     Save as Macro…, Delete, Restore the radio's) on the right, a third
///     of the frame wide each; ocrButton (Callsign OCR, which fills the
///     DX call) between them. The middle row 36 high.
///   - The editor (act on the selected layer), made in code in the TX
///     canvas's left column: Add Text, Edit Text, Font, text colour,
///     outline / border colour (UIColorWell), outline width (menu). Bigger,
///     smaller, undo, redo and trash are in its right column (undoTX:,
///     redoTX:). No alignment control: a text is moved where it goes; new
///     ones are centred (their lines, when more than one).
/// All outlets are optional.
@MainActor
final class SSTVContextViewController: UIViewController, AppPanel, PHPickerViewControllerDelegate,
                                       UIFontPickerViewControllerDelegate, UITextFieldDelegate {
    @IBOutlet var scopeGuide: UIView?
    @IBOutlet private var browserFrame: UIView?
    @IBOutlet private var txFrame: UIView?
    @IBOutlet private var rxFrame: UIView?
    @IBOutlet private var autoButton: UIButton?
    @IBOutlet private var manualButton: UIButton?
    @IBOutlet private var clearButton: UIButton?
    @IBOutlet private var optionsButton: UIButton?
    @IBOutlet private var ocrButton: UIButton?
    /// The editor's controls, made in code, in the TX canvas's left column
    /// (`setUpEditor`).
    private var addTextButton: UIButton?
    private var editTextButton: UIButton?
    private var fontButton: UIButton?
    private var textColorWell: UIColorWell?
    private var outlineColorWell: UIColorWell?
    private var outlineWidthButton: UIButton?
    @IBOutlet private var macroButton: UIButton?
    /// DX call ({CALL}), over the TX canvas on the left (Callsign OCR fills it).
    @IBOutlet private var callField: UITextField?
    /// Undo and redo: the TX canvas's (beside the picture, above the trash).
    private var undoButton: UIButton?
    private var redoButton: UIButton?

    let sstv = SSTVSession()
    private let canvas = SSTVCanvasView()
    let txCanvas = SSTVTXCanvasView()
    private let browser = SSTVBrowserView()
    private let statusLabel = PaddedLabel()
    private var observers: [NSObjectProtocol] = []
    private var closed = false

    var scopePanel: UIViewController? { nil }

    /// Called when the TX mode changes, transmitting starts or ends (the bar).
    var onTXState: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        scopeGuide?.backgroundColor = .clear
        if let f = rxFrame { buildRX(in: f) }
        if let f = browserFrame { buildBrowser(in: f) }
        if let f = txFrame { buildTX(in: f) }

        sstv.onCanvas = { [weak self] in self?.updateCanvas() }
        sstv.onMessage = { [weak self] m, s in self?.show(m, for: s) }
        sstv.onRXState = { [weak self] in self?.updateButtons() }
        sstv.onTransmit = { [weak self] in self?.onTXState?() }
        sstv.onSendProgress = { [weak self] p in self?.txCanvas.sendProgress = p }
        sstv.onPictureSaved = { [weak self] url in self?.readCallsigns(url) }
        observers.append(NotificationCenter.default.addObserver(forName: SSTVStorage.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.browser.reload() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AppModel.dxCallChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.placeholdersChanged()
                self?.updateOCRMenu()                   // the tick on the DX call
                if let self, let f = self.callField, f.text != AppModel.shared.dxCall { f.text = AppModel.shared.dxCall }
            }
        })
        if let b = optionsButton {
            b.setTitle(nil, for: .normal)
            b.setImage(UIImage(systemName: "gearshape"), for: .normal)
        }
        setUpEditor()
        setUpOCR()
        macros = SSTVMacros.load()
        updateMacroMenu()
        browser.reload()
        sstv.start()
        updateOptionsMenu()
        updateButtons()
        updateCanvas()
    }

    func appWillClose() {
        guard !closed else { return }
        closed = true
        txCanvas.endEditing()
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        sstv.stop()
    }

    // MARK: RX

    private func buildRX(in f: UIView) {
        frame(f)
        canvas.frame = f.bounds.insetBy(dx: 3, dy: 3)
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        canvas.emptyText = "Start Auto RX to receive SSTV pictures"
        canvas.onDiscardOld = { [weak self] in self?.sstv.discardOld() }
        canvas.onDiscardNew = { [weak self] in self?.sstv.discardNew() }
        canvas.onQuickDrag = { [weak self] d in self?.quickDrag(d) }
        f.addSubview(canvas)
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = .white
        statusLabel.backgroundColor = UIColor(white: 0, alpha: 0.6)
        statusLabel.layer.cornerRadius = 4
        statusLabel.clipsToBounds = true
        statusLabel.isHidden = true
        f.addSubview(statusLabel)
    }

    private func updateCanvas() {
        canvas.picture = sstv.picture
        canvas.oldPicture = sstv.oldPicture
        canvas.refresh()
    }

    @IBAction func autoRX(_ sender: Any) {
        sstv.toggleAuto()
    }

    @IBAction func manualRX(_ sender: Any) {
        sstv.toggleManual()
    }

    @IBAction func clearRX(_ sender: Any) {
        sstv.clearOrHalt()
    }

    private func updateButtons() {
        let isAuto = sstv.isAuto, isManual = sstv.isManual
        if let b = autoButton { setTitle(b, isAuto ? "Stop Auto RX" : "Start Auto RX") }
        if let b = manualButton { setTitle(b, isManual ? "Stop Manual RX" : "Start Manual RX") }
        autoButton?.isEnabled = !isManual
        manualButton?.isEnabled = !isAuto
        if let b = clearButton { setTitle(b, sstv.clearIsHalt ? "Halt" : "Clear") }
        clearButton?.isEnabled = sstv.canClear
        updateOptionsMenu()
    }

    /// The gear: Manual RX mode (not while a decoder runs), Denoise, Discard
    /// garbage.
    private func updateOptionsMenu() {
        guard let b = optionsButton else { return }
        let idle = !sstv.isAuto && !sstv.isManual
        let current = sstv.manualModeIndex
        let modes = UIMenu(title: "Manual RX Mode", subtitle: current >= 0 && current < SSTVMode.receive.count
                           ? SSTVMode.receive[current].name : "Autodetect",
                           image: UIImage(systemName: "slider.horizontal.3"),
                           children: [UIAction(title: "Autodetect", attributes: idle ? [] : .disabled,
                                               state: current < 0 ? .on : .off) { [weak self] _ in
                               self?.sstv.manualModeIndex = -1
                               self?.updateOptionsMenu()
                           }] + SSTVMode.receive.enumerated().map { i, m in
                               UIAction(title: m.name, attributes: idle ? [] : .disabled,
                                        state: i == current ? .on : .off) { [weak self] _ in
                                   self?.sstv.manualModeIndex = i
                                   self?.updateOptionsMenu()
                               }
                           })
        let d = sstv.denoise
        let denoise = UIMenu(title: "Denoise",
                             subtitle: ["Off", "Classic", "ML"][min(max(d.rawValue, 0), 2)],
                             image: UIImage(systemName: "wand.and.stars"),
                             children: [("Off", SSTVDenoise.off), ("Classic", .classic), ("ML", .ml)].map { title, mode in
                                 UIAction(title: title, state: mode == d ? .on : .off) { [weak self] _ in
                                     self?.sstv.denoise = mode
                                     self?.updateOptionsMenu()
                                 }
                             })
        let garbage = UIAction(title: "Discard Garbage", subtitle: "Unusable pictures go to the Garbage folder",
                               image: UIImage(systemName: "trash.slash"),
                               state: sstv.discardGarbage ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.sstv.discardGarbage.toggle()
            self.updateOptionsMenu()
        }
        b.menu = UIMenu(title: "Classic: the radio's denoiser, on the picture shown only. "
                            + "ML: the radio's neural denoiser on a noisy picture, saved also as NAME_dn.png",
                        children: [modes, denoise, garbage])
        b.showsMenuAsPrimaryAction = true
    }

    // MARK: Browser

    private func buildBrowser(in f: UIView) {
        f.backgroundColor = .clear
        browser.frame = f.bounds.insetBy(dx: 2, dy: 2)
        browser.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        f.addSubview(browser)
        // A tap on a received picture reads its callsigns; on a TX picture
        // nothing (touch and hold, drag).
        browser.received.onOpen = { [weak self] url in self?.readCallsigns(url) }
        for strip in [browser.received, browser.tx] {
            strip.menuProvider = { [weak self] url in self?.pictureMenu(url) }
            strip.onQuickDrag = { [weak self] d in self?.quickDrag(d) }
        }
        browser.tx.onDropImages = { [weak self] providers in
            for p in providers { self?.importImage(p) { _ in } }
        }
        browser.tx.accessoryButton.addTarget(self, action: #selector(addPictures), for: .touchUpInside)
    }

    /// A picture dragged at once from the browser or the RX canvas: it follows the finger;
    /// let go on the TX canvas, it goes there (TX picture: background;
    /// received: a thumbnail).
    private var dragged: (url: URL, view: UIImageView)?

    private func quickDrag(_ d: SSTVQuickDrag) {
        switch d {
        case .began(let url, let image, let p):
            dragged?.view.removeFromSuperview()
            let v = UIImageView(image: image)
            v.contentMode = .scaleAspectFit
            v.bounds = CGRect(x: 0, y: 0, width: 150, height: 120)
            v.alpha = 0.85
            v.layer.shadowColor = UIColor.black.cgColor
            v.layer.shadowOpacity = 0.6
            v.layer.shadowRadius = 8
            v.center = view.convert(p, from: nil)
            v.isUserInteractionEnabled = false
            view.addSubview(v)
            dragged = (url, v)
        case .moved(let p):
            dragged?.view.center = view.convert(p, from: nil)
        case .ended(let p):
            guard let drop = dragged else { return }
            dragged = nil
            let q = txCanvas.convert(p, from: nil)
            if txCanvas.bounds.contains(q) {
                drop.view.removeFromSuperview()
                txCanvas.place(drop.url, at: q)
            } else {
                UIView.animate(withDuration: 0.15, animations: { drop.view.alpha = 0 }) { _ in drop.view.removeFromSuperview() }
            }
        case .cancelled:
            dragged?.view.removeFromSuperview()
            dragged = nil
        }
    }

    private func pictureMenu(_ url: URL) -> UIMenu {
        UIMenu(children: [
            UIAction(title: "Use as TX Background", image: UIImage(systemName: "photo")) { [weak self] _ in
                self?.txCanvas.setBackground(url)
            },
            UIAction(title: "Add to TX Picture", image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
                self?.txCanvas.addPicture(url)
            },
            UIAction(title: "Read Callsigns", image: UIImage(systemName: "text.viewfinder")) { [weak self] _ in
                self?.readCallsigns(url)
            },
            UIAction(title: "Share…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.share(url)
            },
            UIMenu(options: .displayInline, children: [
                UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmDelete(url)
                },
            ]),
        ])
    }

    private func share(_ url: URL) {
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let pop = vc.popoverPresentationController {
            pop.sourceView = browserFrame ?? view
            pop.sourceRect = (browserFrame ?? view).bounds
        }
        present(vc, animated: true)
    }

    /// Deleted for good (there is no Trash here), after asking. An
    /// ML-denoised picture (NAME_dn.png) goes with its original.
    private func confirmDelete(_ url: URL) {
        let alert = UIAlertController(title: "Delete \(url.lastPathComponent)?",
                                      message: "The picture is deleted for good.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { _ in
            var urls = [url]
            let base = url.deletingPathExtension().lastPathComponent
            if base.hasSuffix("_dn") {
                urls.append(url.deletingLastPathComponent()
                    .appendingPathComponent(String(base.dropLast(3))).appendingPathExtension(url.pathExtension))
            }
            for u in urls {
                try? FileManager.default.removeItem(at: u)
                SSTVThumbnails.forget(u)
            }
            NotificationCenter.default.post(name: SSTVStorage.changed, object: nil)
        })
        present(alert, animated: true)
    }

    // MARK: Pictures from other apps

    @objc private func addPictures() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 0
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        for r in results { importImage(r.itemProvider) { _ in } }
    }

    /// A picture from another app, as a PNG in the TX folder (at most 1600
    /// pixels on its long side, turned upright). Its file, or nil.
    func importImage(_ provider: NSItemProvider, completion: @escaping @MainActor (URL?) -> Void) {
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            completion(nil)
            return
        }
        let name = provider.suggestedName
        provider.loadObject(ofClass: UIImage.self) { object, _ in
            let png = (object as? UIImage).flatMap(Self.uprightPNG)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    completion(png.flatMap { Self.writeToTX($0, name: name) })
                }
            }
        }
    }

    private nonisolated static func uprightPNG(_ image: UIImage) -> Data? {
        let longSide = max(image.size.width, image.size.height)
        guard longSide > 0 else { return nil }
        let k = min(1, 1600 / longSide)
        let size = CGSize(width: (image.size.width * k).rounded(), height: (image.size.height * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private static func writeToTX(_ png: Data, name: String?) -> URL? {
        SSTVStorage.prepareTXFolder()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let base = (name?.isEmpty == false ? name! : "picture-\(f.string(from: Date()))")
            .replacingOccurrences(of: "/", with: "-")
        var url = SSTVStorage.txFolder.appendingPathComponent(base).appendingPathExtension("png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = SSTVStorage.txFolder.appendingPathComponent("\(base) \(n)").appendingPathExtension("png")
            n += 1
        }
        guard (try? png.write(to: url, options: .atomic)) != nil else { return nil }
        NotificationCenter.default.post(name: SSTVStorage.changed, object: nil)
        return url
    }

    // MARK: Callsign OCR

    /// The last reading (nil: none yet, or the picture was not readable).
    private var ocrResult: SSTVCallsignReader.Result?
    private var ocrRead = false

    private func setUpOCR() {
        ocrButton?.showsMenuAsPrimaryAction = true
        ocrButton?.isEnabled = false                    // nothing read yet
        SSTVCallsignOCR.shared.prepare()
    }

    /// Reads the callsigns on a picture (its original): the button is
    /// disabled until they are read (at once when the picture was read
    /// before: SSTVCallsignOCR keeps the results in memory). A new reading
    /// stops the one in progress. The thumbnail selected on the TX canvas
    /// is deselected, unless selecting it is what asked the reading.
    private func readCallsigns(_ url: URL, keepSelection: Bool = false) {
        if !keepSelection { txCanvas.deselect() }
        ocrButton?.isEnabled = false
        SSTVCallsignOCR.shared.read(url, own: AppModel.shared.radio.station?.callsign) { [weak self] result in
            guard let self, !self.closed else { return }
            self.ocrResult = result
            self.ocrRead = true
            self.updateOCRMenu()
            self.ocrButton?.isEnabled = true
        }
    }

    /// The thumbnail last selected on the TX canvas: its callsigns are read
    /// when another is selected (not on each change of the same one).
    private var ocrLayerID: UUID?

    /// A thumbnail (picture layer) selected on the TX canvas: its callsigns.
    private func thumbnailSelected(_ layer: SSTVLayer?) {
        guard let layer, layer.kind == .image, !layer.path.isEmpty else {
            ocrLayerID = nil
            return
        }
        guard layer.id != ocrLayerID else { return }
        ocrLayerID = layer.id
        readCallsigns(URL(fileURLWithPath: layer.path), keepSelection: true)
    }

    /// The suggestions (the likeliest first), then the other callsigns
    /// found under "Uncertain" ("?": a doubtful character read as its
    /// second choice). The DX call has a tick.
    private func updateOCRMenu() {
        guard let b = ocrButton, ocrRead else { return }
        let dx = AppModel.shared.dxCall
        func item(_ c: SSTVCallsignReader.Callsign?, call: String) -> UIAction {
            var sub: [String] = []
            if let c {
                sub.append("\(Int((c.confidence * 100).rounded())) %")
                if c.role == .sender { sub.append("sender") } else if c.role == .addressee { sub.append("addressee") }
            }
            let title = call + (c?.isVariant == true ? "?" : "")
            return UIAction(title: title, subtitle: sub.isEmpty ? nil : sub.joined(separator: " · "),
                            state: call == dx ? .on : .off) { _ in
                AppModel.shared.dxCall = call
            }
        }
        var items: [UIMenuElement] = []
        if let r = ocrResult {
            let found = Dictionary(r.callsigns.map { ($0.call, $0) }, uniquingKeysWith: { a, _ in a })
            items = r.suggestions.map { item(found[$0], call: $0) }
            let others = r.callsigns.filter { !r.suggestions.contains($0.call) }
            if !others.isEmpty {
                items.append(UIMenu(title: "Uncertain", options: .displayInline,
                                    children: others.map { item($0, call: $0.call) }))
            }
            if items.isEmpty { items = [UIAction(title: "No callsigns found", attributes: .disabled) { _ in }] }
        } else {
            items = [UIAction(title: "Picture not readable", attributes: .disabled) { _ in }]
        }
        b.menu = UIMenu(children: items)
    }

    // MARK: TX

    private func buildTX(in f: UIView) {
        frame(f)
        txCanvas.frame = f.bounds.insetBy(dx: 3, dy: 3)
        txCanvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let size = SSTVSession.canvasSize(sstv.txMode)
        txCanvas.canvasSize = CGSize(width: size.width, height: size.height)
        txCanvas.grayscale = sstv.txMode.isMonochrome
        f.addSubview(txCanvas)
        if let d = SSTVSession.loadComposition() { txCanvas.composition.data = d }
        txCanvas.composition.resolve = { [weak self] t in self?.sstv.placeholders(sending: false).resolve(t) ?? t }
        txCanvas.changed(undoable: false)
        txCanvas.onChange = { [weak self] in
            guard let self else { return }
            SSTVSession.storeComposition(self.txCanvas.composition.data)
            self.onTXState?()
            self.updateUndo()
        }
        txCanvas.onSelect = { [weak self] l in
            self?.syncEditor(l)
            self?.updateMacroMenu()
            self?.thumbnailSelected(l)
        }
        txCanvas.keepImage = { [weak self] provider, done in self?.importImage(provider, completion: done) }
        // A received picture or one from another app: its callsigns are
        // read; not a TX picture (from the TX strip, the background).
        txCanvas.onDropped = { [weak self] url, fromOtherApp in
            guard fromOtherApp || !SSTVStorage.isTXPicture(url) else { return }
            self?.readCallsigns(url)
        }
    }

    /// The TX mode: the canvas takes its size.
    var txMode: SSTVMode {
        get { sstv.txMode }
        set {
            sstv.txMode = newValue
            let size = SSTVSession.canvasSize(newValue)
            txCanvas.canvasSize = CGSize(width: size.width, height: size.height)
            txCanvas.grayscale = newValue.isMonochrome
            txCanvas.changed(undoable: false)                // {MODE}
        }
    }

    var hasPicture: Bool {
        txCanvas.composition.background != nil || !txCanvas.composition.data.layers.isEmpty
    }

    /// {CALL}, {RST}: the picture follows.
    func placeholdersChanged() {
        txCanvas.changed(undoable: false)
    }

    /// Sends the TX canvas in the TX mode. Returns why it cannot, or nil.
    func transmit() -> String? {
        txCanvas.endEditing()
        let texts = txCanvas.composition.data.layers.filter { $0.kind == .text }.map(\.text)
        if let problem = sstv.transmitProblem(hasPicture: hasPicture, texts: texts) { return problem }
        let size = SSTVSession.canvasSize(sstv.txMode)
        let shown = txCanvas.composition.resolve
        let onAir = sstv.placeholders(sending: true)
        // The texts as sent (the real call, not <CALL>): their width too.
        txCanvas.composition.resolve = { onAir.resolve($0) }
        txCanvas.composition.fitTexts()
        defer {
            txCanvas.composition.resolve = shown
            txCanvas.composition.fitTexts()
        }
        guard let pic = txCanvas.composition.render(width: size.width, height: size.height) else {
            return "Cannot draw the picture"
        }
        return sstv.transmit(rgb: pic.rgb)
    }

    // MARK: Editor controls

    private static let outlineWidths = [0.0, 1, 2, 3, 4, 6]

    /// A button of the TX canvas's left column: an SF Symbol only, blue
    /// (grey when off), as the canvas's undo, redo and trash.
    private func columnButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system, primaryAction: UIAction { _ in action() })
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 24)), for: .normal)
        b.accessibilityLabel = label
        b.showsLargeContentViewer = true
        b.largeContentTitle = label
        b.frame.size = CGSize(width: 44, height: 44)
        return b
    }

    private func setUpEditor() {
        // The left column of the TX canvas: add text, edit text, font,
        // text colour, outline / border colour, outline width.
        addTextButton = columnButton("character.textbox", "Add Text") { [weak self] in self?.txCanvas.addText() }
        editTextButton = columnButton("pencil", "Edit Text") { [weak self] in self?.txCanvas.editSelectedText() }
        fontButton = columnButton("textformat", "Font") { [weak self] in
            guard let self else { return }
            self.showFont(self)
        }
        textColorWell = UIColorWell(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        outlineColorWell = UIColorWell(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        // The outline width: its value, in the same plain blue style, larger.
        var wc = UIButton.Configuration.plain()
        wc.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        wc.attributedTitle = AttributedString("2 px", attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 19, weight: .semibold)]))
        wc.titleLineBreakMode = .byClipping
        let width = UIButton(configuration: wc)
        width.accessibilityLabel = "Outline width"
        outlineWidthButton = width
        txCanvas.leftControls = [addTextButton, editTextButton, fontButton, textColorWell, outlineColorWell, outlineWidthButton]
            .compactMap { $0 }

        if let f = callField {
            // White, black text, well rounded.
            f.borderStyle = .none
            f.backgroundColor = .white
            f.textColor = .black
            f.tintColor = .systemBlue
            f.layer.cornerRadius = 18
            f.layer.masksToBounds = true
            f.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
            f.leftViewMode = .always
            f.attributedPlaceholder = NSAttributedString(string: "DX call",
                                                         attributes: [.foregroundColor: UIColor.systemGray])
            f.overrideUserInterfaceStyle = .light     // the clear button dark on white
            f.text = AppModel.shared.dxCall
            f.autocapitalizationType = .allCharacters
            f.autocorrectionType = .no
            f.spellCheckingType = .no
            f.returnKeyType = .done
            f.clearButtonMode = .whileEditing
            f.delegate = self
        }

        for w in [textColorWell, outlineColorWell] {
            w?.supportsAlpha = false
            w?.backgroundColor = .clear
        }
        // Views in the XIB (Interface Builder has no colour well): the
        // actions are connected here.
        textColorWell?.addTarget(self, action: #selector(textColorChanged(_:)), for: .valueChanged)
        outlineColorWell?.addTarget(self, action: #selector(outlineColorChanged(_:)), for: .valueChanged)
        textColorWell?.title = "Text colour"
        outlineColorWell?.title = "Outline / border colour"
        // Undo and redo: on the TX canvas, above its trash.
        undoButton = txCanvas.undoButton
        redoButton = txCanvas.redoButton
        undoButton?.addTarget(self, action: #selector(undoTX(_:)), for: .touchUpInside)
        redoButton?.addTarget(self, action: #selector(redoTX(_:)), for: .touchUpInside)
        syncEditor(nil)
        updateUndo()
    }

    /// The controls follow the selected layer: texts all of them, pictures
    /// the outline (border) only.
    private func syncEditor(_ l: SSTVLayer?) {
        let text = l?.kind == .text
        fontButton?.isEnabled = text
        editTextButton?.isEnabled = text
        textColorWell?.isEnabled = text
        outlineColorWell?.isEnabled = l != nil
        outlineWidthButton?.isEnabled = l != nil
        if let l {
            if text { textColorWell?.selectedColor = l.color.ui }
            outlineColorWell?.selectedColor = l.outlineColor.ui
        }
        updateOutlineWidthMenu(l)
        updateUndo()
    }

    private func updateOutlineWidthMenu(_ l: SSTVLayer?) {
        guard let b = outlineWidthButton else { return }
        let current = Int((l?.outlineWidth ?? 2).rounded())
        b.menu = UIMenu(title: "Text outline, picture border", children: Self.outlineWidths.map { w in
            UIAction(title: w == 0 ? "No outline" : "\(Int(w)) px", state: Int(w) == current ? .on : .off) { [weak self] _ in
                self?.txCanvas.updateSelected { $0.outlineWidth = w }
            }
        })
        b.showsMenuAsPrimaryAction = true
        setTitle(b, "\(current) px")
    }

    private func updateUndo() {
        undoButton?.isEnabled = txCanvas.undoManager?.canUndo ?? false
        redoButton?.isEnabled = txCanvas.undoManager?.canRedo ?? false
    }

    @IBAction func addText(_ sender: Any) {
        txCanvas.addText()
    }

    // MARK: DX call

    /// Typing in the DX field updates the call at once (upper case).
    @IBAction func callEdited(_ sender: UITextField) {
        let upper = (sender.text ?? "").uppercased()
        if upper != sender.text { sender.text = upper }
        AppModel.shared.dxCall = upper.trimmingCharacters(in: .whitespaces)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func textFieldShouldClear(_ textField: UITextField) -> Bool {
        if textField === callField { AppModel.shared.dxCall = "" }
        return true
    }

    /// A message from the footer (why TX did not start or stopped), at the
    /// top left of the RX canvas.
    func showMessage(_ text: String) {
        show(text, for: 6)
    }

    @IBAction func undoTX(_ sender: Any) {
        txCanvas.endEditing()
        txCanvas.undoManager?.undo()
        updateUndo()
    }

    @IBAction func redoTX(_ sender: Any) {
        txCanvas.endEditing()
        txCanvas.undoManager?.redo()
        updateUndo()
    }

    @IBAction func textColorChanged(_ sender: UIColorWell) {
        guard let c = sender.selectedColor else { return }
        txCanvas.updateSelected(coalesce: true) { $0.color = SSTVColor(c) }
    }

    @IBAction func outlineColorChanged(_ sender: UIColorWell) {
        guard let c = sender.selectedColor else { return }
        txCanvas.updateSelected(coalesce: true) { $0.outlineColor = SSTVColor(c) }
    }

    /// The font of the selected text (its size stays: the corners change it).
    @IBAction func showFont(_ sender: Any) {
        guard let l = txCanvas.selected, l.kind == .text else { return }
        let config = UIFontPickerViewController.Configuration()
        config.includeFaces = true
        let picker = UIFontPickerViewController(configuration: config)
        picker.selectedFontDescriptor = txCanvas.composition.font(l).fontDescriptor
        picker.delegate = self
        picker.modalPresentationStyle = .popover
        if let b = fontButton, let pop = picker.popoverPresentationController {
            pop.sourceView = b
            pop.sourceRect = b.bounds
        }
        present(picker, animated: true)
    }

    func fontPickerViewControllerDidPickFont(_ viewController: UIFontPickerViewController) {
        guard let d = viewController.selectedFontDescriptor, let l = txCanvas.selected, l.kind == .text else { return }
        let name = UIFont(descriptor: d, size: CGFloat(l.fontSize)).fontName
        txCanvas.updateSelected { $0.fontName = name }
    }

    // MARK: Macros

    private var macros: [SSTVMacro] = []

    private func updateMacroMenu() {
        guard let b = macroButton else { return }
        let current = txCanvas.composition.data.macroName
        let list = macros.map { m in
            UIAction(title: m.name, state: m.name == current ? .on : .off) { [weak self] _ in
                self?.load(m)
                self?.updateMacroMenu()
            }
        }
        var tools: [UIMenuElement] = [
            UIAction(title: "Save as Macro…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                self?.saveMacro()
            },
        ]
        if let current {
            tools.append(UIAction(title: "Delete “\(current)”…", image: UIImage(systemName: "trash"),
                                  attributes: .destructive) { [weak self] _ in
                self?.deleteMacro()
            })
        }
        tools.append(UIAction(title: "Restore the Radio's Macros", image: UIImage(systemName: "arrow.counterclockwise")) { [weak self] _ in
            guard let self else { return }
            for m in SSTVMacros.radio where !self.macros.contains(where: { $0.name == m.name }) { self.macros.append(m) }
            SSTVMacros.save(self.macros)
            self.updateMacroMenu()
        })
        b.menu = UIMenu(title: "Macros", children: [
            UIAction(title: "No macros", state: current == nil ? .on : .off) { [weak self] _ in
                // The macro's texts go; your own texts and pictures stay.
                self?.txCanvas.edit { d in
                    d.layers.removeAll { $0.fromMacro == true }
                    d.macroName = nil
                }
                self?.updateMacroMenu()
            },
            UIMenu(options: .displayInline, children: list),
            UIMenu(options: .displayInline, children: tools),
        ])
        b.showsMenuAsPrimaryAction = true
        setTitle(b, current ?? "No macros")             // the name only: "Macro: " did not fit
    }

    /// The macro's texts in place of the previous macro's; the background
    /// too if it was saved with one. Undoable.
    private func load(_ m: SSTVMacro) {
        txCanvas.endEditing()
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
            if let bg = m.backgroundPath, let real = SSTVStorage.locate(bg) {
                d.backgroundPath = real
                d.zoom = 1; d.offsetX = 0; d.offsetY = 0
            }
            d.macroName = m.name
        }
    }

    private func saveMacro() {
        txCanvas.endEditing()
        let texts = txCanvas.composition.data.layers.filter { $0.kind == .text }
        guard !texts.isEmpty else {
            show("No texts to save: add some with Add Text", for: 4)
            return
        }
        let alert = UIAlertController(title: "Save as Macro",
                                      message: "The texts of the TX picture, with their place, font and colours. "
                                        + "Placeholders: \(SSTVPlaceholders.help)",
                                      preferredStyle: .alert)
        alert.addTextField { f in
            f.placeholder = "Name"
            f.text = self.txCanvas.composition.data.macroName
            f.autocapitalizationType = .allCharacters
            f.clearButtonMode = .whileEditing
        }
        let background = txCanvas.composition.data.backgroundPath
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
            self?.storeMacro(alert?.textFields?.first?.text, background: nil)
        })
        if background != nil {
            alert.addAction(UIAlertAction(title: "Save with the Background", style: .default) { [weak self, weak alert] _ in
                self?.storeMacro(alert?.textFields?.first?.text, background: background)
            })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    private func storeMacro(_ name: String?, background: String?) {
        let n = (name ?? "").trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        var layers = txCanvas.composition.data.layers.filter { $0.kind == .text }
        for i in layers.indices { layers[i].fromMacro = true }
        let m = SSTVMacro(name: n, layers: layers, backgroundPath: background)
        if let i = macros.firstIndex(where: { $0.name == n }) { macros[i] = m } else { macros.append(m) }
        SSTVMacros.save(macros)
        // The texts on the canvas are now this macro's.
        txCanvas.edit { d in
            for i in d.layers.indices where d.layers[i].kind == .text { d.layers[i].fromMacro = true }
            d.macroName = n
        }
        updateMacroMenu()
        show("Macro “\(n)” saved", for: 4)
    }

    private func deleteMacro() {
        guard let n = txCanvas.composition.data.macroName, let i = macros.firstIndex(where: { $0.name == n }) else { return }
        let alert = UIAlertController(title: "Delete the macro “\(n)”?", message: "The texts on the TX picture stay.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.macros.remove(at: i)
            SSTVMacros.save(self.macros)
            self.txCanvas.edit { d in
                for j in d.layers.indices { d.layers[j].fromMacro = nil }
                d.macroName = nil
            }
            self.updateMacroMenu()
        })
        present(alert, animated: true)
    }

    // MARK: Helpers

    private func frame(_ f: UIView) {
        f.backgroundColor = .black
        f.layer.cornerRadius = 6
        f.layer.borderWidth = 1
        f.layer.borderColor = DSCStyle.line.cgColor
        f.clipsToBounds = true
    }

    private func setTitle(_ b: UIButton, _ title: String) {
        b.setStyledTitle(title)
    }

    // MARK: Messages

    private var hideWork: DispatchWorkItem?

    /// A message at the top left of the RX canvas; seconds nil: until the next.
    private func show(_ text: String, for seconds: Double?) {
        guard let f = rxFrame else { return }
        hideWork?.cancel()
        statusLabel.text = text
        let size = statusLabel.sizeThatFits(CGSize(width: f.bounds.width - 20, height: 40))
        statusLabel.frame = CGRect(x: 8, y: 6, width: min(size.width, f.bounds.width - 16), height: size.height)
        statusLabel.autoresizingMask = [.flexibleRightMargin, .flexibleBottomMargin]
        statusLabel.isHidden = false
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.statusLabel.isHidden = true }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
