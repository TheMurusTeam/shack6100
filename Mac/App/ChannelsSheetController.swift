import AppKit
import ShackCore
import UniformTypeIdentifiers
import X6100Kit

/// CHANNELS: the saved channels in a sheet over the main window. Clicking a
/// channel tunes to it (frequency, mode, AGC, PRE, ATT; in RTTY the
/// frequency only); double-click or Return tunes and closes. New, Edit,
/// Delete, and Import / Export of the radio's channels.json.
@MainActor
final class ChannelsSheetController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate,
    NSSearchFieldDelegate {
    private let radio: Radio
    private let frequencyOnly: Bool
    private let table = NSTableView()
    private let search = NSSearchField()
    private let countLabel = NSTextField(labelWithString: "")
    private let editButton = NSButton(title: "Edit…", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Delete", target: nil, action: nil)
    private var tuneButton: NSButton?
    private var shown: [Int] = []          // indices in the library, after the search
    private var tuning = false

    private var library: ChannelLibrary { .shared }

    init(radio: Radio, frequencyOnly: Bool) {
        self.radio = radio
        self.frequencyOnly = frequencyOnly
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
                         styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        w.minSize = NSSize(width: 560, height: 320)
        super.init(window: w)
        build()
        reload()
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged),
                                               name: ChannelLibrary.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("built in code") }

    /// Opens over `parent`; the sheet keeps itself alive until closed.
    private static var current: ChannelsSheetController?

    static func show(over parent: NSWindow, radio: Radio, frequencyOnly: Bool) {
        guard current == nil else { return }
        let c = ChannelsSheetController(radio: radio, frequencyOnly: frequencyOnly)
        current = c
        parent.beginSheet(c.window!) { _ in current = nil }
        c.window?.makeFirstResponder(c.table)
        c.selectCurrent()
    }

    // MARK: Layout

    private func build() {
        guard let content = window?.contentView else { return }
        let title = NSTextField(labelWithString: "Channels")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 20, y: 444, width: 200, height: 20)
        title.autoresizingMask = [.minYMargin]
        content.addSubview(title)

        search.frame = NSRect(x: 440, y: 442, width: 220, height: 24)
        search.autoresizingMask = [.minXMargin, .minYMargin]
        search.placeholderString = "Name or frequency"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged(_:))
        content.addSubview(search)

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 56, width: 640, height: 376))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let columns: [(String, String, CGFloat)] = [("name", "Name", 230), ("freq", "Frequency (kHz)", 120),
                                                    ("mode", "Mode", 70), ("agc", "AGC", 60),
                                                    ("pre", "PRE", 44), ("att", "ATT", 44)]
        for (id, t, w) in columns {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = t
            c.width = w
            if id == "freq" { c.headerCell.alignment = .right }
            table.addTableColumn(c)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.registerForDraggedTypes([Self.rowType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(tuneAndClose(_:))
        table.rowHeight = 20
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        scroll.documentView = table
        content.addSubview(scroll)

        func button(_ t: String, _ x: CGFloat, _ w: CGFloat, _ a: Selector, right: Bool = false) -> NSButton {
            let b = NSButton(title: t, target: self, action: a)
            b.bezelStyle = .rounded
            b.frame = NSRect(x: x, y: 14, width: w, height: 30)
            b.autoresizingMask = right ? [.minXMargin, .maxYMargin] : [.maxXMargin, .maxYMargin]
            content.addSubview(b)
            return b
        }
        _ = button("New…", 14, 80, #selector(newChannel(_:)))
        editButton.target = self
        editButton.action = #selector(editChannel(_:))
        editButton.bezelStyle = .rounded
        editButton.frame = NSRect(x: 94, y: 14, width: 80, height: 30)
        content.addSubview(editButton)
        deleteButton.target = self
        deleteButton.action = #selector(deleteChannel(_:))
        deleteButton.bezelStyle = .rounded
        deleteButton.frame = NSRect(x: 174, y: 14, width: 80, height: 30)
        content.addSubview(deleteButton)
        let more = NSPopUpButton(frame: NSRect(x: 258, y: 17, width: 44, height: 26), pullsDown: true)
        more.bezelStyle = .rounded
        more.addItem(withTitle: "")
        more.item(at: 0)?.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "More")
        for (t, a) in [("Import channels.json…", #selector(importFile(_:))),
                       ("Export channels.json…", #selector(exportFile(_:)))] {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: "")
            i.target = self
            more.menu?.addItem(i)
        }
        more.autoresizingMask = [.maxXMargin, .maxYMargin]
        content.addSubview(more)

        countLabel.frame = NSRect(x: 310, y: 21, width: 170, height: 16)
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor
        countLabel.autoresizingMask = [.maxXMargin, .maxYMargin]
        content.addSubview(countLabel)

        let close = button("Close", 586, 80, #selector(closeSheet(_:)), right: true)
        close.keyEquivalent = "\u{1b}"
        let tune = button("Tune", 506, 80, #selector(tuneAndClose(_:)), right: true)
        tune.keyEquivalent = "\r"
        tuneButton = tune
    }

    // MARK: Data

    @objc private func libraryChanged() { reload() }

    private func reload() {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        shown = library.channels.indices.filter { i in
            guard !q.isEmpty else { return true }
            let c = library.channels[i]
            return c.name.lowercased().contains(q) || khz(c.frequency).contains(q)
        }
        let selected = selectedIndices
        table.reloadData()
        let rows = IndexSet(selected.compactMap { shown.firstIndex(of: $0) })
        if !rows.isEmpty {
            tuning = true
            table.selectRowIndexes(rows, byExtendingSelection: false)
            tuning = false
        }
        let n = library.channels.count
        countLabel.stringValue = q.isEmpty ? "\(n) channels" : "\(shown.count) of \(n) channels"
        syncButtons()
    }

    /// The selected channel when exactly one row is selected.
    private var selectedIndex: Int? {
        let rows = table.selectedRowIndexes
        guard rows.count == 1, let r = rows.first, r < shown.count else { return nil }
        return shown[r]
    }

    /// Library indices of all the selected rows, ascending.
    private var selectedIndices: [Int] {
        table.selectedRowIndexes.filter { $0 < shown.count }.map { shown[$0] }.sorted()
    }

    private func syncButtons() {
        let single = selectedIndex != nil
        editButton.isEnabled = single
        tuneButton?.isEnabled = single
        deleteButton.isEnabled = !selectedIndices.isEmpty
    }

    /// The channel the radio is on, if any, selected (without tuning).
    private func selectCurrent() {
        guard let f = radio.frequency, let c = library.channel(at: f, tolerance: 0),
              let i = library.channels.firstIndex(of: c), let row = shown.firstIndex(of: i) else { return }
        tuning = true
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        tuning = false
        syncButtons()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn?.identifier.rawValue else { return nil }
        let c = library.channels[shown[row]]
        let id = NSUserInterfaceItemIdentifier("cell-\(col)")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTextField) ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = id
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        cell.alignment = col == "freq" ? .right : (col == "pre" || col == "att" ? .center : .left)
        cell.font = col == "freq" ? .monospacedDigitSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 13)
        switch col {
        case "name": cell.stringValue = c.name
        case "freq": cell.stringValue = khz(c.frequency)
        case "mode": cell.stringValue = c.mode.label
        case "agc": cell.stringValue = c.agc.title
        case "pre": cell.stringValue = c.preamp ? "●" : ""
        case "att": cell.stringValue = c.attenuator ? "●" : ""
        default: break
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        syncButtons()
        guard !tuning, let i = selectedIndex else { return }
        library.tune(library.channels[i], radio: radio, frequencyOnly: frequencyOnly)
    }

    // MARK: Drag and drop (reorder)

    private static let rowType = NSPasteboard.PasteboardType("com.themurusteam.shack6100.channel-row")

    /// Rows move only on the full list: with a search the gaps would make the drop ambiguous.
    private var canReorder: Bool {
        search.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard canReorder, row < shown.count else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(shown[row]), forType: Self.rowType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard canReorder, (info.draggingSource as? NSTableView) === table else { return [] }
        if dropOperation == .on { tableView.setDropRow(row, dropOperation: .above) }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard canReorder else { return false }
        let moved = (info.draggingPasteboard.pasteboardItems ?? [])
            .compactMap { $0.string(forType: Self.rowType).flatMap(Int.init) }
        var list = library.channels
        let from = Set(moved.filter { $0 >= 0 && $0 < list.count })
        guard !from.isEmpty else { return false }
        let items = from.sorted().map { list[$0] }
        let target = row - from.filter { $0 < row }.count
        list = list.indices.filter { !from.contains($0) }.map { list[$0] }
        let at = min(max(target, 0), list.count)
        list.insert(contentsOf: items, at: at)
        guard list != library.channels else { return false }
        library.set(list)
        let rows = IndexSet(integersIn: at..<(at + items.count))
        tuning = true
        table.selectRowIndexes(rows, byExtendingSelection: false)
        table.scrollRowToVisible(at)
        tuning = false
        syncButtons()
        return true
    }

    @objc private func searchChanged(_ sender: Any?) { reload() }

    func controlTextDidChange(_ obj: Notification) { reload() }

    /// "11750", "7878.47"
    private func khz(_ hz: Int) -> String {
        let k = Double(hz) / 1000
        if hz % 1000 == 0 { return String(format: "%.0f", k) }
        if hz % 100 == 0 { return String(format: "%.1f", k) }
        if hz % 10 == 0 { return String(format: "%.2f", k) }
        return String(format: "%.3f", k)
    }

    // MARK: Actions

    @objc private func tuneAndClose(_ sender: Any?) {
        if let i = selectedIndex { library.tune(library.channels[i], radio: radio, frequencyOnly: frequencyOnly) }
        closeSheet(nil)
    }

    @objc private func closeSheet(_ sender: Any?) {
        guard let w = window else { return }
        w.sheetParent?.endSheet(w)
    }

    @objc private func newChannel(_ sender: Any?) {
        let f = radio.frequency ?? 7_100_000
        let name = library.stations(at: f).first?.name ?? ""
        var c = Channel(name: name, frequency: f, mode: radio.mode ?? .usb, agc: radio.agc ?? .auto,
                        preamp: radio.functions[.preamp] ?? false, attenuator: radio.attenuator ?? false)
        guard edit(&c, title: "New Channel") else { return }
        var list = library.channels
        guard list.count < ChannelFile.maxChannels else {
            return alert("The list is full", "The radio keeps at most \(ChannelFile.maxChannels) channels.")
        }
        list.append(c)
        search.stringValue = ""
        library.set(list)
        select(list.count - 1)
    }

    @objc private func editChannel(_ sender: Any?) {
        guard let i = selectedIndex else { return }
        var c = library.channels[i]
        guard edit(&c, title: "Edit Channel") else { return }
        var list = library.channels
        list[i] = c
        library.set(list)
        select(i)
    }

    @objc private func deleteChannel(_ sender: Any?) {
        let indices = selectedIndices
        guard !indices.isEmpty else { return }
        let doomed = indices.map { library.channels[$0] }
        let a = NSAlert()
        if doomed.count == 1, let c = doomed.first {
            a.messageText = "Delete “\(c.name)”?"
            a.informativeText = "\(khz(c.frequency)) kHz \(c.mode.label)"
        } else {
            a.messageText = "Delete \(doomed.count) channels?"
            let names = doomed.prefix(8).map(\.name).joined(separator: ", ")
            a.informativeText = doomed.count > 8 ? names + ", …" : names
        }
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window!) { [weak self] r in
            guard r == .alertFirstButtonReturn, let self else { return }
            var list = self.library.channels
            guard indices.allSatisfy({ $0 < list.count }),
                  indices.map({ list[$0] }) == doomed else { return }
            for i in indices.reversed() { list.remove(at: i) }
            self.tuning = true
            self.table.deselectAll(nil)
            self.tuning = false
            self.library.set(list)
        }
    }

    private func select(_ index: Int) {
        guard let row = shown.firstIndex(of: index) else { return }
        tuning = true
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        tuning = false
        syncButtons()
    }

    /// The channel's fields in an alert; false: cancelled.
    private func edit(_ c: inout Channel, title: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = frequencyOnly ? "In CW and RTTY only the frequency of a channel is used." : ""
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 150))
        func label(_ t: String, _ y: CGFloat) {
            let l = NSTextField(labelWithString: t)
            l.alignment = .right
            l.frame = NSRect(x: 0, y: y + 3, width: 80, height: 17)
            box.addSubview(l)
        }
        label("Name", 124)
        let name = NSTextField(frame: NSRect(x: 88, y: 122, width: 212, height: 22))
        name.stringValue = c.name
        name.placeholderString = "Up to \(Channel.nameMax) characters"
        box.addSubview(name)
        label("kHz", 94)
        let freq = NSTextField(frame: NSRect(x: 88, y: 92, width: 120, height: 22))
        freq.stringValue = khz(c.frequency)
        freq.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        box.addSubview(freq)
        label("Mode", 62)
        let mode = NSPopUpButton(frame: NSRect(x: 86, y: 60, width: 100, height: 25))
        for m in OperatingMode.allCases { mode.addItem(withTitle: m.label) }
        mode.selectItem(withTitle: c.mode.label)
        box.addSubview(mode)
        label("AGC", 32)
        let agc = NSPopUpButton(frame: NSRect(x: 86, y: 30, width: 100, height: 25))
        for g in [AGCMode.off, .slow, .fast, .auto] { agc.addItem(withTitle: g.title) }
        agc.selectItem(withTitle: c.agc.title)
        box.addSubview(agc)
        let pre = NSButton(checkboxWithTitle: "PRE", target: nil, action: nil)
        pre.frame = NSRect(x: 88, y: 2, width: 60, height: 20)
        pre.state = c.preamp ? .on : .off
        box.addSubview(pre)
        let att = NSButton(checkboxWithTitle: "ATT", target: nil, action: nil)
        att.frame = NSRect(x: 150, y: 2, width: 60, height: 20)
        att.state = c.attenuator ? .on : .off
        box.addSubview(att)
        a.accessoryView = box
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = name
        while true {
            guard a.runModal() == .alertFirstButtonReturn else { return false }
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            let k = Double(freq.stringValue.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
            guard !n.isEmpty, let k, k >= 30, k <= 75_000 else {
                NSSound.beep()
                a.informativeText = n.isEmpty ? "The channel needs a name." : "Frequency in kHz, 30 to 75000."
                continue
            }
            c.name = String(n.prefix(Channel.nameMax))
            c.frequency = Int((k * 1000).rounded())
            c.mode = OperatingMode.allCases[max(mode.indexOfSelectedItem, 0)]
            c.agc = AGCMode(name: agc.titleOfSelectedItem ?? "AUTO") ?? .auto
            c.preamp = pre.state == .on
            c.attenuator = att.state == .on
            return true
        }
    }

    @objc private func importFile(_ sender: Any?) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        p.message = "A channels.json from the radio's SD card (or exported here): it replaces the list."
        p.beginSheetModal(for: window!) { [weak self] r in
            guard r == .OK, let url = p.url, let self else { return }
            do {
                let list = try ChannelFile.decode(Data(contentsOf: url))
                self.library.set(list)
            } catch {
                self.alert("Cannot import", error.localizedDescription)
            }
        }
    }

    @objc private func exportFile(_ sender: Any?) {
        let p = NSSavePanel()
        p.allowedContentTypes = [.json]
        p.nameFieldStringValue = "channels.json"
        p.message = "For the radio: put it on the SD card as /mnt/channels.json."
        p.beginSheetModal(for: window!) { [weak self] r in
            guard r == .OK, let url = p.url, let self else { return }
            do {
                try ChannelFile.encode(self.library.channels).write(to: url, options: .atomic)
            } catch {
                self.alert("Cannot export", error.localizedDescription)
            }
        }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.beginSheetModal(for: window!)
    }
}
