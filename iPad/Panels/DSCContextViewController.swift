import UIKit
import ShackCore
import X6100Kit

/// App area of DSC (listening only), as the Mac's DSCContextViewController:
/// the views of ShackCore's DSCSession. The scope stays (lower, as in the
/// other digital apps) with the two tones marked; here: the channel, the
/// filter, the calls (tap one) and the selected call in full.
///
/// Station names: Documents/dsc_ships.bin if you put one there (same
/// format, the firmware's src/dsc/make_ships_db.py), else the app's.
///
/// XIB: DSCContextViewController.xib (File's Owner: DSCContextViewController)
///   - listFrame, detailFrame: views the list and the detail are built in
/// In the footer, DSCFooter.xib (File's Owner: this class too, read before
/// this view by MainViewController's PanelFooterViewController):
///   - channelButton, filterButton: UIButton (menus filled in code)
///   - clearButton → clearCalls:
///   - scopeGuide: a view the scope is laid over (top left, as wide as the
///     list); the detail can then go up to the radio panel
/// On the iPhone (Pocket, PocketDSCPanel.xib) the list and the detail share
/// one place, one at a time:
///   - pageControl: UISegmentedControl → pageChanged: (Calls, Call;
///     segments set in code); tapping a call shows "Call"
/// All outlets are optional.
@MainActor
final class DSCContextViewController: UIViewController, AppPanel {
    @IBOutlet private var channelButton: UIButton?
    @IBOutlet private var filterButton: UIButton?
    @IBOutlet private var clearButton: UIButton?
    @IBOutlet private var listFrame: UIView?
    @IBOutlet private var detailFrame: UIView?
    @IBOutlet private var pageControl: UISegmentedControl?
    /// Where the scope goes: over the list's column, above the channel row.
    @IBOutlet var scopeGuide: UIView?

    let dsc = DSCSession()
    private let list = DSCCallListView()
    private let detail = DSCDetailView()
    private var closed = false

    var scopePanel: UIViewController? { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        scopeGuide?.backgroundColor = .clear
        if let f = listFrame {
            DSCStyle.frame(f)
            list.frame = f.bounds
            list.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            f.addSubview(list)
        }
        if let f = detailFrame {
            DSCStyle.frame(f)
            f.backgroundColor = DSCStyle.panel
            detail.frame = f.bounds
            detail.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            f.addSubview(detail)
        }
        detail.presenter = self
        // Pages (the iPhone): the list taller, four calls.
        if let c = pageControl {
            list.cardsShown = 4
            c.removeAllSegments()
            for (i, t) in ["Calls", "Call"].enumerated() { c.insertSegment(withTitle: t, at: i, animated: false) }
            list.onTap = { [weak self] _ in self?.showPage(1) }
        }
        list.onSelect = { [weak self] e in self?.detail.show(e) }
        list.filter = dsc.callFilter
        list.set(dsc.entries)
        if let first = dsc.entries.first(where: { dsc.callFilter.passes($0.call) }) { list.select(first.call.id) }

        dsc.onAdded = { [weak self] e in self?.list.add(e) }
        dsc.onUpdated = { [weak self] e in self?.list.update(e) }
        dsc.onChannel = { [weak self] in self?.updateChannel() }

        dsc.start(database: Self.databasePath)
        updateFilterButton()
        updateChannel()
        showPage(0)
    }

    // MARK: Pages (the iPhone)

    @IBAction func pageChanged(_ sender: UISegmentedControl) { showPage(sender.selectedSegmentIndex) }

    /// 0: the calls, 1: the one selected. Nothing without a page control
    /// (the iPad shows both side by side).
    private func showPage(_ i: Int) {
        guard let c = pageControl else { return }
        c.selectedSegmentIndex = i
        listFrame?.isHidden = i != 0
        detailFrame?.isHidden = i != 1
    }

    func appWillClose() {
        guard !closed else { return }
        closed = true
        dsc.stop()
    }

    /// Documents/dsc_ships.bin if there is one (your own list), else the app's.
    static var databasePath: String? {
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let path = docs.appendingPathComponent("dsc_ships.bin").path
            if FileManager.default.fileExists(atPath: path) { return path }
        }
        return Bundle.main.path(forResource: "dsc_ships", ofType: "bin")
    }

    // MARK: Channel and filter

    /// The channel menu, by group as on the radio; the current one ticked
    /// (no channel when the radio was tuned elsewhere).
    private func updateChannel() {
        list.emptyText = "Listening on \(DSCStyle.khz(dsc.channelHz)) kHz – no calls yet"
        guard let b = channelButton else { return }
        let on = dsc.isOnChannel
        b.menu = UIMenu(children: DSCChannels.groups.map { g in
            UIMenu(title: g.title, options: .displayInline, children: g.channels.map { ch in
                UIAction(title: "\(DSCStyle.khz(ch.hz)) kHz  \(ch.label)",
                         state: on && ch.hz == dsc.channelHz ? .on : .off) { [weak self] _ in
                    self?.dsc.setChannel(ch.hz)
                }
            })
        })
        b.showsMenuAsPrimaryAction = true
        setTitle(b, on ? "Channel: \(DSCStyle.khz(dsc.channelHz)) kHz" : "Channel: —")
    }

    private func updateFilterButton() {
        guard let b = filterButton else { return }
        b.menu = UIMenu(title: "Distress and urgency calls are always shown", children: DSCCallFilter.allCases.map { f in
            UIAction(title: f.title, state: f == dsc.callFilter ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.dsc.callFilter = f
                self.list.filter = f
                self.updateFilterButton()
            }
        })
        b.showsMenuAsPrimaryAction = true
        setTitle(b, dsc.callFilter.title)
    }

    private func setTitle(_ b: UIButton, _ title: String) {
        b.setStyledTitle(title)
    }

    @IBAction func clearCalls(_ sender: Any) {
        dsc.clear()
        list.clear()
    }
}
