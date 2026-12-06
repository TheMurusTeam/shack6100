import AppKit
import X6100Kit

/// The list of FT8/FT4/FT2 messages: one line per message, a separator at
/// each slot, newest at the bottom (it follows the new lines unless you
/// have scrolled up). Built in code inside a container view of the XIB.
///
/// Rows filled as on the radio (table_view.c: its colours at 50% over
/// black), white text: CQ green, messages to you red, what you transmit
/// blue, the DX station's messages amber, the separators grey. The
/// selected row is lighter. Each message shows the sender's flag and
/// country, and the distance from your locator when its locator is known
/// (sent now or earlier).
@MainActor
final class FTxMessageList: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    struct Info {
        var flag = ""
        var country = ""
        var km: Int?
    }

    enum Row {
        case slot(start: Double, title: String)
        case message(time: Double, decode: FTxDecode, message: FTxMessage, info: Info, isTX: Bool)
    }

    /// Double-click on a message (not on your own).
    var onDoubleClick: ((FTxMessage, FTxDecode, Double) -> Void)?

    var ownCall = "" { didSet { if ownCall != oldValue { refilter() } } }
    var ownGrid = "" { didSet { if ownGrid != oldValue { table.reloadData() } } }
    var dxCall = "" { didSet { if dxCall != oldValue { refilter() } } }
    /// All messages, or only CQ, yours and the DX station's.
    var showAll = true { didSet { if showAll != oldValue { refilter() } } }

    static let maxRows = 1500
    static var font: NSFont { .monospacedSystemFont(ofSize: 12, weight: .regular) }
    static let textColor = NSColor.white
    static let separatorTextColor = NSColor(calibratedWhite: 0.75, alpha: 1)
    static let background = NSColor.black
    // The radio's fills, 50% over black.
    static let cqFill = NSColor(srgbRed: 0, green: 0xDD / 510.0, blue: 0, alpha: 1)
    static let toMeFill = NSColor(srgbRed: 0.5, green: 0, blue: 0, alpha: 1)
    static let txFill = NSColor(srgbRed: 0, green: 0, blue: 0.5, alpha: 1)
    static let dxFill = NSColor(srgbRed: 0.55, green: 0.36, blue: 0, alpha: 1)
    static let separatorFill = NSColor(calibratedWhite: 0x30 / 510.0, alpha: 1)

    /// Every row received; `rows` is what is shown.
    private var allRows: [Row] = []
    private(set) var rows: [Row] = []
    /// Locators heard, by call: for the distance of messages without one.
    private var grids: [String: String] = [:]
    let scrollView = NSScrollView()
    private let table = NSTableView()

    private static let columns: [(id: String, title: String, width: CGFloat, alignment: NSTextAlignment)] = [
        // Beside the map: the message column gives way.
        ("utc", "UTC", 62, .left),
        ("db", "dB", 32, .right),
        ("dt", "DT", 36, .right),
        ("freq", "Freq", 42, .right),
        ("msg", "Message", 210, .left),
        ("country", "Country", 140, .left),
        ("km", "km", 48, .right),
    ]

    private static let utc: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// Builds the list inside `container`, filling it.
    func install(in container: NSView, inset: CGFloat = 4) {
        for (id, title, width, alignment) in Self.columns {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = width
            c.minWidth = 30
            c.headerCell.alignment = alignment
            c.resizingMask = id == "msg" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            table.addTableColumn(c)
        }
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 18
        table.intercellSpacing = NSSize(width: 5, height: 0)
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = Self.background
        table.gridStyleMask = []
        table.style = .plain
        table.floatsGroupRows = false
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Self.background
        scrollView.appearance = NSAppearance(named: .darkAqua)
        scrollView.borderType = .noBorder
        scrollView.frame = container.bounds.insetBy(dx: inset, dy: inset)
        scrollView.autoresizingMask = [.width, .height]
        container.addSubview(scrollView)
    }

    // MARK: Content

    /// A slot's messages, under a separator line.
    func add(_ result: FTxSlotResult, band: String?) {
        let title = "\(Self.utc.string(from: Date(timeIntervalSince1970: result.slotStart)))  \(result.ftxProtocol.name)"
            + (band.map { "  \($0)" } ?? "")
        var new: [Row] = [.slot(start: result.slotStart, title: title)]
        let messages = result.decodes.sorted { $0.frequency < $1.frequency }.map { ($0, FTxMessage($0.text)) }
        for (_, m) in messages {
            if let from = m.from, let g = m.grid { grids[FTxMessage.base(from)] = g }
        }
        for (d, m) in messages {
            new.append(.message(time: result.slotStart, decode: d, message: m, info: info(for: m), isTX: false))
        }
        append(new)
    }

    /// What we transmit, in the list (blue).
    func addTX(text: String, slotStart: Double, frequency: Int) {
        let d = FTxDecode(text: text, snr: 0, dt: 0, frequency: frequency)
        append([.message(time: slotStart, decode: d, message: FTxMessage(text), info: Info(), isTX: true)])
    }

    /// The rows and locators heard, to put back later.
    struct Saved {
        fileprivate var rows: [Row]
        fileprivate var grids: [String: String]
    }

    var saved: Saved { Saved(rows: allRows, grids: grids) }

    func restore(_ s: Saved) {
        allRows = s.rows
        grids = s.grids
        refilter()
        if !rows.isEmpty { table.scrollRowToVisible(rows.count - 1) }
    }

    func clear() {
        allRows = []
        rows = []
        table.reloadData()
    }

    private func append(_ new: [Row]) {
        let follow = isAtBottom
        allRows += new
        if allRows.count > Self.maxRows { allRows.removeFirst(allRows.count - Self.maxRows) }
        rows = allRows.filter(isShown)
        table.reloadData()
        if follow, !rows.isEmpty { table.scrollRowToVisible(rows.count - 1) }
    }

    private func refilter() {
        rows = allRows.filter(isShown)
        table.reloadData()
    }

    private func isShown(_ row: Row) -> Bool {
        guard !showAll, case .message(_, _, let m, _, let isTX) = row else { return true }
        return isTX || m.kind == .cq || involvesMe(m) || involvesDX(m)
    }

    private func involvesMe(_ m: FTxMessage) -> Bool { m.isAddressed(to: ownCall) || m.isSent(by: ownCall) }

    private func involvesDX(_ m: FTxMessage) -> Bool {
        !dxCall.isEmpty && (m.isSent(by: dxCall) || m.isAddressed(to: dxCall))
    }

    private func info(for m: FTxMessage) -> Info {
        guard let from = m.from else { return Info() }
        var i = Info()
        if let e = DXCC.shared.lookup(from) {
            i.flag = e.flag
            i.country = e.displayName
        }
        i.km = distance(of: m)
        return i
    }

    private func distance(of m: FTxMessage) -> Int? {
        guard !ownGrid.isEmpty, let from = m.from, let g = m.grid ?? grids[FTxMessage.base(from)] else { return nil }
        return Maidenhead.distanceKm(ownGrid, g)
    }

    private var isAtBottom: Bool {
        guard let doc = scrollView.documentView else { return true }
        let visible = scrollView.contentView.bounds
        return visible.maxY >= doc.bounds.maxY - table.rowHeight * 2 || rows.isEmpty
    }

    // MARK: NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .slot = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .message = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .slot(_, let title):
            let field = label(tableView, id: "slot")
            field.stringValue = "— \(title) —"
            field.alignment = .center
            field.font = .systemFont(ofSize: 10)
            field.textColor = Self.separatorTextColor
            return field

        case .message(let time, let d, let m, let info, let isTX):
            guard let id = tableColumn?.identifier.rawValue else { return nil }
            let field = label(tableView, id: id)
            field.font = id == "country" ? .systemFont(ofSize: 12) : Self.font
            field.textColor = Self.textColor
            field.alignment = Self.columns.first { $0.id == id }?.alignment ?? .left
            switch id {
            case "utc": field.stringValue = Self.utc.string(from: Date(timeIntervalSince1970: time))
            case "db": field.stringValue = isTX ? "TX" : String(format: "%+d", d.snr)
            case "dt": field.stringValue = isTX ? "" : String(format: "%.1f", d.dt)
            case "freq": field.stringValue = "\(d.frequency)"
            case "msg": field.stringValue = m.text
            case "country": field.stringValue = info.flag.isEmpty ? info.country : "\(info.flag) \(info.country)"
            case "km":
                // Computed again if the own locator came later.
                field.stringValue = isTX ? "" : (info.km ?? distance(of: m)).map { "\($0)" } ?? ""
            default: field.stringValue = ""
            }
            return field
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = RowView()
        view.fill = fill(for: rows[row])
        return view
    }

    /// The radio's order: to you first, then CQ; your own in blue, the DX
    /// station's in amber.
    private func fill(for row: Row) -> NSColor? {
        switch row {
        case .slot: return Self.separatorFill
        case .message(_, _, let m, _, let isTX):
            if isTX { return Self.txFill }
            if m.isAddressed(to: ownCall) { return Self.toMeFill }
            if involvesDX(m) { return Self.dxFill }
            if m.kind == .cq { return Self.cqFill }
            return nil
        }
    }

    private func label(_ tableView: NSTableView, id: String) -> NSTextField {
        let identifier = NSUserInterfaceItemIdentifier("ftx.\(id)")
        if let f = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTextField { return f }
        let f = NSTextField(labelWithString: "")
        f.identifier = identifier
        f.lineBreakMode = .byTruncatingTail
        f.cell?.truncatesLastVisibleLine = true
        return f
    }

    // MARK: Right-click: the calls of the message on QRZ.COM

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard rows.indices.contains(row), case .message(_, _, let m, _, _) = rows[row] else { return }
        var seen = Set<String>()
        for c in [m.from, m.to].compactMap({ $0 }) {
            guard let call = Callsign.base(c), seen.insert(call).inserted, call != Callsign.base(ownCall) else { continue }
            menu.addItem(QRZ.menuItem(for: call))
        }
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = table.clickedRow
        guard rows.indices.contains(row), case .message(let time, let d, let m, _, let isTX) = rows[row], !isTX else { return }
        onDoubleClick?(m, d, time)
    }

    /// A row filled with its colour; selected: lighter.
    private final class RowView: NSTableRowView {
        var fill: NSColor?

        override func drawBackground(in dirtyRect: NSRect) {
            (fill ?? FTxMessageList.background).setFill()
            bounds.fill()
        }

        override func drawSelection(in dirtyRect: NSRect) {
            let base = fill ?? NSColor(calibratedWhite: 0.12, alpha: 1)
            (base.blended(withFraction: 0.25, of: .white) ?? base).setFill()
            bounds.fill()
        }

        override var isEmphasized: Bool {
            get { false }
            set {}
        }
    }
}
