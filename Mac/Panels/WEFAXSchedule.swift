import AppKit
import ShackCore
import X6100Kit

/// The schedule of the station the radio is tuned to, in a window of its
/// own (WEFAX app, Schedule… button): UTC, local time, how long until it,
/// the chart; the next one stands out. Follows the tuning; refreshed every
/// 30 s.
@MainActor
final class WEFAXScheduleWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = WEFAXScheduleWindowController()

    /// The station shown (nil: the radio is not on a station of the list).
    var station: WEFAXFrequency? {
        didSet {
            guard station != oldValue else { return }
            reload(scrollToNext: true)
        }
    }

    private let header = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()
    private var timer: Timer?
    private var now = 0
    private var next: Int?

    private init() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: true)
        panel.title = "WEFAX Schedule"
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.minSize = NSSize(width: 420, height: 240)
        panel.setFrameAutosaveName("WEFAXSchedule")
        super.init(window: panel)
        build(in: panel.contentView!)
    }

    required init?(coder: NSCoder) {
        fatalError("Made in code")
    }

    func showWindow() {
        if !(window?.isVisible ?? false) { window?.center() }
        reload(scrollToNext: true)
        showWindow(nil)
        startTimer()
    }

    func closeWindow() {
        timer?.invalidate()
        timer = nil
        window?.orderOut(nil)
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.isVisible == true else { return }
                self.reload(scrollToNext: false)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Layout

    private func build(in content: NSView) {
        header.font = .systemFont(ofSize: 13)
        header.frame = NSRect(x: 12, y: content.bounds.height - 58, width: content.bounds.width - 24, height: 50)
        header.autoresizingMask = [.width, .minYMargin]
        content.addSubview(header)

        for (id, title, width) in [("utc", "UTC", 54.0), ("local", "Local", 54.0), ("when", "When", 76.0), ("chart", "Chart", 380.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = width
            c.minWidth = 40
            c.resizingMask = id == "chart" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            table.addTableColumn(c)
        }
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.rowHeight = 20
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.style = .plain
        table.dataSource = self
        table.delegate = self

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: content.bounds.width, height: content.bounds.height - 66))
        scroll.autoresizingMask = [.width, .height]
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        content.addSubview(scroll)
    }

    private func reload(scrollToNext: Bool) {
        now = WEFAXBroadcast.utcMinute(Date())
        let utcNow = String(format: "%02ld:%02ld UTC", now / 60, now % 60)
        if let s = station {
            next = WEFAXBroadcast.next(in: s.schedule, now: now)
            var text = "\(s.call.isEmpty ? s.place : s.call)  \(s.place), \(s.country)   "
                + "\(WEFAXContextViewController.khz(s.hz)) kHz  (dial \(WEFAXContextViewController.khz(WEFAX.dialHz(station: s.hz))) USB)"
                + "   –   \(utcNow)"
            if s.schedule.isEmpty { text += "\nNo schedule for this frequency." }
            if !s.note.isEmpty { text += "\n\(s.note)" }
            header.stringValue = text
            window?.title = "WEFAX Schedule – \(s.call.isEmpty ? s.place : s.call) \(WEFAXContextViewController.khz(s.hz)) kHz"
        } else {
            next = nil
            header.stringValue = "Not a station of the list.   –   \(utcNow)"
            window?.title = "WEFAX Schedule"
        }
        table.reloadData()
        if scrollToNext, let next {
            // The next one with a few earlier ones above it.
            table.scrollRowToVisible(max(0, next - 3))
            table.scrollRowToVisible(next)
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        station?.schedule.count ?? 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let b = station?.schedule[row], let id = tableColumn?.identifier.rawValue else { return nil }
        let field = (tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier(id), owner: nil) as? NSTextField)
            ?? {
                let f = NSTextField(labelWithString: "")
                f.identifier = NSUserInterfaceItemIdentifier(id)
                f.lineBreakMode = .byTruncatingTail
                return f
            }()
        switch id {
        case "utc": field.stringValue = b.time
        case "local": field.stringValue = WEFAXTimes.local(b.minute)
        case "when": field.stringValue = WEFAXBroadcast.waitText(b.wait(now: now))
        default:
            field.stringValue = b.text
            field.toolTip = b.text
        }
        let isNext = row == next
        let weight: NSFont.Weight = isNext ? .bold : .regular
        field.font = id == "chart" ? .systemFont(ofSize: 12, weight: weight)
            : .monospacedDigitSystemFont(ofSize: 12, weight: weight)
        field.textColor = isNext ? .controlAccentColor : .labelColor
        return field
    }
}

/// WEFAX in the footer, where other apps have their TX bar: the next
/// broadcast of the station the radio is tuned to, and the fax's zoom
/// (Normal: the width of the view, scrolling; Full: the whole fax).
final class WEFAXFooterBarViewController: PanelViewController {
    private weak var panel: WEFAXContextViewController?
    private let line1 = NSTextField(labelWithString: "")
    private let line2 = NSTextField(labelWithString: "")
    private let zoomPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    init(panel: WEFAXContextViewController) {
        self.panel = panel
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("Made in code")
    }

    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 624, height: 48))
        for (i, l) in [line1, line2].enumerated() {
            l.font = i == 0 ? .monospacedDigitSystemFont(ofSize: 12, weight: .semibold) : .systemFont(ofSize: 11)
            l.textColor = i == 0 ? .labelColor : .secondaryLabelColor
            l.lineBreakMode = .byTruncatingTail
            l.frame = NSRect(x: 8, y: i == 0 ? 25 : 7, width: 466, height: 16)
            l.autoresizingMask = [.width]
            v.addSubview(l)
        }
        zoomPopup.addItems(withTitles: ["Zoom: Normal", "Zoom: Full"])
        zoomPopup.frame = NSRect(x: 482, y: 11, width: 136, height: 25)
        zoomPopup.autoresizingMask = [.minXMargin]
        zoomPopup.target = self
        zoomPopup.action = #selector(zoomChanged(_:))
        zoomPopup.toolTip = "Normal: the fax at the width of the view, scrolling. Full: the whole fax."
        v.addSubview(zoomPopup)
        view = v
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        observer = NotificationCenter.default.addObserver(forName: WEFAXContextViewController.stationChanged,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        zoomPopup.selectItem(at: panel?.zoomIsFull == true ? 1 : 0)
        refresh()
    }

    @objc private func zoomChanged(_ sender: NSPopUpButton) {
        panel?.zoomIsFull = sender.indexOfSelectedItem == 1
    }

    override func panelWillClose() {
        timer?.invalidate()
        timer = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func refresh() {
        guard let s = panel?.currentStation else {
            line1.stringValue = "WEFAX: not a station of the list"
            line2.stringValue = ""
            return
        }
        let name = s.call.isEmpty ? s.place : s.call
        let now = WEFAXBroadcast.utcMinute(Date())
        guard let i = WEFAXBroadcast.next(in: s.schedule, now: now) else {
            line1.stringValue = "\(name) \(WEFAXContextViewController.khz(s.hz)) kHz: no schedule"
            line2.stringValue = s.note
            return
        }
        let b = s.schedule[i]
        line1.stringValue = "Next \(name): \(b.time) UTC (\(WEFAXTimes.local(b.minute)) local), "
            + WEFAXBroadcast.waitText(b.wait(now: now))
        line2.stringValue = b.text
        line2.toolTip = b.text
    }
}
