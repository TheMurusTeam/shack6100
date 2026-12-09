import UIKit
import ShackCore
import X6100Kit

/// App area of NAVTEX (listening only), laid out as DSC: the views of
/// ShackCore's NAVTEXSession. Left: the scope (over `scopeGuide`), the
/// controls, the bulletins in a grid of 2 × 3 whole cards (tap one to open
/// it; touch and hold: share, delete). Right, from the radio panel down: the
/// plain SITOR-B text as it comes, and the bulletin opened (its header and
/// the text with the radio's colours).
///
/// Bulletins: Documents/NAVTEX (visible in the Files app), one file each,
/// the radio's format (files from its /mnt/navtex can be put there).
///
/// XIB: NAVTEXContextViewController.xib (File's Owner: NAVTEXContextViewController)
///   - scopeGuide: the view the scope is laid over (top left)
///   - listFrame, rawFrame, detailFrame: views the grid, the plain text and
///     the open bulletin are built in
/// In the footer, NAVTEXFooter.xib (File's Owner: this class too, read
/// before this view by MainViewController's PanelFooterViewController):
///   - frequencyButton, waitButton: UIButton (menus filled in code)
///   - scanButton → scan: (touch and hold: from the lowest frequency)
///   - clearButton → clearText:
/// On the iPhone (Pocket, PocketNAVTEXPanel.xib) the three areas share one
/// place, one at a time:
///   - pageControl: UISegmentedControl → pageChanged: (Bulletins, Bulletin,
///     Text; segments set in code); opening a bulletin shows "Bulletin"
/// All outlets are optional.
@MainActor
final class NAVTEXContextViewController: UIViewController, AppPanel {
    @IBOutlet var scopeGuide: UIView?
    @IBOutlet private var frequencyButton: UIButton?
    @IBOutlet private var scanButton: UIButton?
    @IBOutlet private var waitButton: UIButton?
    @IBOutlet private var clearButton: UIButton?
    @IBOutlet private var listFrame: UIView?
    @IBOutlet private var rawFrame: UIView?
    @IBOutlet private var detailFrame: UIView?
    @IBOutlet private var pageControl: UISegmentedControl?

    let navtex = NAVTEXSession(folder: NAVTEXContextViewController.folder)
    private let grid = NAVTEXBulletinGrid()
    private let rawView = UITextView()
    private let header = NAVTEXHeaderView()
    private let bodyView = UITextView()
    private let emptyDetail = UILabel()
    private let statusLabel = PaddedLabel()
    private var openFile: String?
    private var closed = false

    /// The bulletin open, kept while another app is shown, until quitting.
    private static var savedOpen: String?

    static var folder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("NAVTEX")
    }

    var scopePanel: UIViewController? { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        scopeGuide?.backgroundColor = .clear
        if let f = listFrame {
            NAVTEXStyle.frame(f)
            grid.frame = f.bounds
            grid.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            f.addSubview(grid)
        }
        if let f = rawFrame { buildRaw(in: f) }
        if let f = detailFrame { buildDetail(in: f) }
        // Pages (the iPhone): one column of wide cards, four in view.
        grid.rows = pageControl == nil ? 2 : 4
        if pageControl != nil { grid.columns = 1 }
        if let c = pageControl {
            c.removeAllSegments()
            for (i, t) in ["Bulletins", "Bulletin", "Text"].enumerated() { c.insertSegment(withTitle: t, at: i, animated: false) }
        }
        grid.emptyText = "No NAVTEX bulletins yet"
        grid.onOpen = { [weak self] it in self?.open(it) }
        grid.menuProvider = { [weak self] it in self?.bulletinMenu(it) }
        grid.show(navtex.store.items)
        rawView.text = navtex.rawText
        scrollRawToEnd()

        navtex.onText = { [weak self] s in self?.rawAppend(s) }
        navtex.onBulletin = { [weak self] it in self?.received(it) }
        navtex.onMessage = { [weak self] m in self?.show(m) }
        navtex.onScanState = { [weak self] in self?.updateScanButton() }
        navtex.onReceiving = { [weak self] r in self?.grid.isReceiving = r }
        navtex.onChannel = { [weak self] in self?.updateFrequencyButton() }

        navtex.start()
        if let f = Self.savedOpen, let it = navtex.store.items.first(where: { $0.file == f }) {
            open(it)
        } else {
            showDetail(nil)
        }
        updateFrequencyButton()
        updateWaitButton()
        updateScanButton()
        if let b = scanButton {
            b.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(scanFromLowest(_:))))
        }
        showPage(0)
    }

    // MARK: Pages (the iPhone)

    @IBAction func pageChanged(_ sender: UISegmentedControl) { showPage(sender.selectedSegmentIndex) }

    /// 0: the bulletins, 1: the one open, 2: the plain text. Nothing without
    /// a page control (the iPad shows the three side by side).
    private func showPage(_ i: Int) {
        guard let c = pageControl else { return }
        c.selectedSegmentIndex = i
        listFrame?.isHidden = i != 0
        detailFrame?.isHidden = i != 1
        rawFrame?.isHidden = i != 2
        if i == 2 { scrollRawToEnd() }
    }

    func appWillClose() {
        guard !closed else { return }
        closed = true
        Self.savedOpen = openFile
        navtex.stop()
    }

    // MARK: Plain text

    private func buildRaw(in f: UIView) {
        NAVTEXStyle.frame(f)
        f.backgroundColor = NAVTEXStyle.panel
        rawView.frame = f.bounds.insetBy(dx: 4, dy: 4)
        rawView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        rawView.backgroundColor = NAVTEXStyle.panel
        rawView.textColor = NAVTEXStyle.text
        rawView.font = NAVTEXStyle.textFont
        rawView.isEditable = false
        rawView.isSelectable = true
        rawView.indicatorStyle = .white
        rawView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        f.addSubview(rawView)
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .white
        statusLabel.backgroundColor = UIColor(white: 0, alpha: 0.7)
        statusLabel.layer.cornerRadius = 4
        statusLabel.clipsToBounds = true
        statusLabel.isHidden = true
        f.addSubview(statusLabel)
    }

    /// Follows the end unless scrolled up to read.
    private func rawAppend(_ s: String) {
        let atEnd = rawView.contentOffset.y + rawView.bounds.height >= rawView.contentSize.height - 30
        let storage = rawView.textStorage
        storage.beginEditing()
        storage.append(NSAttributedString(string: s, attributes: [.font: NAVTEXStyle.textFont,
                                                                    .foregroundColor: NAVTEXStyle.text]))
        if storage.length > NAVTEXSession.rawMax {
            // The oldest lines go: cut at a line end.
            let cut = storage.length - NAVTEXSession.rawMax * 3 / 4
            let ns = storage.string as NSString
            let nl = ns.range(of: "\n", options: [], range: NSRange(location: cut, length: ns.length - cut))
            storage.deleteCharacters(in: NSRange(location: 0, length: nl.location == NSNotFound ? cut : nl.location + 1))
        }
        storage.endEditing()
        if atEnd { scrollRawToEnd() }
    }

    private func scrollRawToEnd() {
        rawView.layoutIfNeeded()
        let bottom = max(rawView.contentSize.height - rawView.bounds.height + rawView.adjustedContentInset.bottom,
                         -rawView.adjustedContentInset.top)
        rawView.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
    }

    @IBAction func clearText(_ sender: Any) {
        rawView.text = ""
        navtex.clearText()
    }

    // MARK: Bulletin

    /// Header and text with constraints: the frame's size in the XIB is not
    /// its size on screen (frames computed at load cut the header).
    private func buildDetail(in f: UIView) {
        NAVTEXStyle.frame(f)
        f.backgroundColor = NAVTEXStyle.panel
        header.translatesAutoresizingMaskIntoConstraints = false
        bodyView.translatesAutoresizingMaskIntoConstraints = false
        f.addSubview(header)
        f.addSubview(bodyView)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: f.topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: f.leadingAnchor, constant: 10),
            header.trailingAnchor.constraint(equalTo: f.trailingAnchor, constant: -10),
            header.heightAnchor.constraint(equalToConstant: NAVTEXHeaderView.height),
            bodyView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            bodyView.leadingAnchor.constraint(equalTo: f.leadingAnchor, constant: 10),
            bodyView.trailingAnchor.constraint(equalTo: f.trailingAnchor, constant: -10),
            bodyView.bottomAnchor.constraint(equalTo: f.bottomAnchor, constant: -10),
        ])
        bodyView.backgroundColor = NAVTEXStyle.panel
        bodyView.isEditable = false
        bodyView.isSelectable = true
        bodyView.indicatorStyle = .white
        bodyView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        f.addSubview(bodyView)
        emptyDetail.text = "Tap a bulletin to open it."
        emptyDetail.textColor = NAVTEXStyle.sub
        emptyDetail.font = .systemFont(ofSize: 15)
        emptyDetail.textAlignment = .center
        emptyDetail.frame = f.bounds
        emptyDetail.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        f.addSubview(emptyDetail)
    }

    private func showDetail(_ it: NAVTEXStore.Item?) {
        let shown = it != nil
        header.isHidden = !shown
        bodyView.isHidden = !shown
        emptyDetail.isHidden = shown
    }

    private func open(_ it: NAVTEXStore.Item, showingIt: Bool = true) {
        guard let b = navtex.store.bulletin(it) else {
            show("Cannot read \(it.file)")
            return
        }
        openFile = it.file
        header.item = it
        let i = navtex.store.items.firstIndex { $0.file == it.file }.map { $0 + 1 } ?? 0
        header.position = "\(i) / \(navtex.store.items.count)"
        bodyView.attributedText = NAVTEXStyle.body(b)
        bodyView.setContentOffset(.zero, animated: false)
        showDetail(it)
        grid.select(it.file)
        if showingIt { showPage(1) }
    }

    private func closeBulletin() {
        openFile = nil
        showDetail(nil)
        grid.select(nil)
    }

    private func received(_ item: NAVTEXStore.Item) {
        grid.show(navtex.store.items)
        grid.select(openFile)
        if item.file == openFile { open(item, showingIt: false) }     // received again: improved
    }

    private func bulletinMenu(_ it: NAVTEXStore.Item) -> UIMenu {
        let url = navtex.store.url(of: it)
        return UIMenu(children: [
            UIAction(title: "Open", image: UIImage(systemName: "doc.text")) { [weak self] _ in self?.open(it) },
            UIAction(title: "Share…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.share(url)
            },
            UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.delete(it)
            },
        ])
    }

    private func share(_ url: URL) {
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let pop = vc.popoverPresentationController {
            pop.sourceView = listFrame ?? view
            pop.sourceRect = (listFrame ?? view).bounds
        }
        present(vc, animated: true)
    }

    private func delete(_ it: NAVTEXStore.Item) {
        navtex.store.delete(it)
        if openFile == it.file { closeBulletin() }
        grid.show(navtex.store.items)
        grid.select(openFile)
        show("Bulletin deleted")
    }

    // MARK: Frequency and scan

    private func updateFrequencyButton() {
        guard let b = frequencyButton else { return }
        let current = navtex.currentChannel
        b.menu = UIMenu(children: NAVTEXFrequencies.groups.map { g in
            UIMenu(title: g.title, options: .displayInline, children: g.channels.map { ch in
                UIAction(title: "\(NAVTEXFrequencies.khz(ch.hz)) kHz  \(ch.label)",
                         state: ch.hz == current ? .on : .off) { [weak self] _ in
                    self?.navtex.choose(ch.hz)
                }
            })
        })
        b.showsMenuAsPrimaryAction = true
        setTitle(b, current.map { "\(NAVTEXFrequencies.khz($0)) kHz" } ?? "Not in the list")
    }

    private func updateWaitButton() {
        guard let b = waitButton else { return }
        b.menu = UIMenu(title: "Scan: the time the radio needs after a frequency change before the tones are measured",
                        children: NAVTEXScan.waits.enumerated().map { i, w in
            UIAction(title: String(format: "Wait %.1f s", w), state: i == navtex.waitIndex ? .on : .off) { [weak self] _ in
                self?.navtex.waitIndex = i
                self?.updateWaitButton()
            }
        })
        b.showsMenuAsPrimaryAction = true
        setTitle(b, String(format: "Wait %.1f s", NAVTEXScan.waits[navtex.waitIndex]))
    }

    @IBAction func scan(_ sender: Any) {
        navtex.toggleScan()
        updateScanButton()
    }

    @objc private func scanFromLowest(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        navtex.toggleScan(fromLowest: true)
        updateScanButton()
    }

    private func updateScanButton() {
        guard let b = scanButton else { return }
        setTitle(b, navtex.isScanning ? "Stop Scan" : "Scan")
    }

    private func setTitle(_ b: UIButton, _ title: String) {
        b.setStyledTitle(title)
    }

    // MARK: Messages

    private var hideWork: DispatchWorkItem?

    /// A short message at the bottom right of the plain text, for a few seconds.
    private func show(_ text: String, for seconds: Double = 4) {
        guard let f = rawFrame else { return }
        hideWork?.cancel()
        statusLabel.text = text
        let size = statusLabel.sizeThatFits(CGSize(width: f.bounds.width - 28, height: 40))
        statusLabel.frame = CGRect(x: f.bounds.maxX - size.width - 14, y: f.bounds.maxY - size.height - 10,
                                   width: size.width, height: size.height)
        statusLabel.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
        statusLabel.isHidden = false
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.statusLabel.isHidden = true }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
