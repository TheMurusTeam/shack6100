import UIKit
import UniformTypeIdentifiers
import ShackCore
import X6100Kit

/// The channels (the 1KO125 firmware's CHANNELS), as the Mac's Channels
/// sheet: a popover from the radio panel's Channels button.
///
/// - Tap a channel: tunes to it (frequency, mode, AGC, PRE, ATT; in RTTY the
///   frequency only); the one the radio is on has the check mark.
/// - Search by name or kHz.
/// - Swipe: Edit, Delete. "+": a new channel with the radio's settings.
/// - Edit: select several to delete; drag to reorder (without a search).
/// - The ⋯ menu: Import / Export channels.json (the radio's SD card file).
@MainActor
final class ChannelsViewController: UITableViewController, UISearchResultsUpdating,
                                    UIDocumentPickerDelegate, RadioObserver {
    static func present(from source: UIView, in host: UIViewController, frequencyOnly: Bool) {
        let vc = ChannelsViewController(frequencyOnly: frequencyOnly)
        let nav = UINavigationController(rootViewController: vc)
        nav.preferredContentSize = CGSize(width: 520, height: 640)
        host.presentPopover(nav, from: source)
    }

    private let frequencyOnly: Bool
    private var library: ChannelLibrary { .shared }
    private var radio: Radio { AppModel.shared.radio }
    private let search = UISearchController(searchResultsController: nil)
    /// Library indices of the rows shown (the search's matches).
    private var shown: [Int] = []
    private var query: String {
        (search.searchBar.text ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    }
    private lazy var deleteItem = UIBarButtonItem(title: "Delete", style: .plain, target: self,
                                                  action: #selector(deleteSelected))
    private var importing = false

    init(frequencyOnly: Bool) {
        self.frequencyOnly = frequencyOnly
        super.init(style: .plain)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Channels"
        tableView.allowsMultipleSelectionDuringEditing = true
        // 52 on the iPad; on the iPhone (Pocket) as tall as the name and
        // details need (larger text and margins there).
        if UIDevice.current.userInterfaceIdiom == .phone {
            tableView.rowHeight = UITableView.automaticDimension
            tableView.estimatedRowHeight = 52
        } else {
            tableView.rowHeight = 52
        }
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Name or kHz"
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self,
                                                           action: #selector(close))
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: [
            UIAction(title: "Import channels.json…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                self?.importFile()
            },
            UIAction(title: "Export channels.json…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.exportFile()
            },
        ]))
        navigationItem.rightBarButtonItems = [
            editButtonItem,
            UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(newChannel)),
            more,
        ]
        toolbarItems = [UIBarButtonItem(systemItem: .flexibleSpace), deleteItem]
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged),
                                               name: ChannelLibrary.didChange, object: nil)
        radio.addObserver(self)
        reload()
        scrollToCurrent()
    }

    // MARK: Data

    @objc private func libraryChanged() { reload() }

    private func reload() {
        let q = query
        shown = library.channels.indices.filter { i in
            guard !q.isEmpty else { return true }
            let c = library.channels[i]
            return c.name.lowercased().contains(q) || Self.khz(c.frequency).contains(q)
        }
        tableView.reloadData()
        let n = library.channels.count
        navigationItem.prompt = nil
        title = q.isEmpty ? "Channels (\(n))" : "Channels (\(shown.count) of \(n))"
        syncToolbar()
    }

    /// The channel the radio is on (exactly).
    private var currentIndex: Int? {
        guard let f = radio.frequency, let c = library.channel(at: f, tolerance: 0) else { return nil }
        return library.channels.firstIndex(of: c)
    }

    private func scrollToCurrent() {
        guard let i = currentIndex, let row = shown.firstIndex(of: i) else { return }
        tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: .middle, animated: false)
    }

    /// "11750", "7878.47"
    static func khz(_ hz: Int) -> String {
        let k = Double(hz) / 1000
        if hz % 1000 == 0 { return String(format: "%.0f", k) }
        if hz % 100 == 0 { return String(format: "%.1f", k) }
        if hz % 10 == 0 { return String(format: "%.2f", k) }
        return String(format: "%.3f", k)
    }

    func updateSearchResults(for searchController: UISearchController) { reload() }

    // MARK: Table

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "c")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "c")
        let i = shown[indexPath.row]
        let c = library.channels[i]
        var conf = cell.defaultContentConfiguration()
        conf.text = c.name
        var details = ["\(Self.khz(c.frequency)) kHz", Channel.modeName(c.mode), "AGC \(c.agc.title)"]
        if c.preamp { details.append("PRE") }
        if c.attenuator { details.append("ATT") }
        conf.secondaryText = details.joined(separator: "  ·  ")
        conf.secondaryTextProperties.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        conf.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = conf
        cell.accessoryType = i == currentIndex ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if isEditing {
            syncToolbar()
            return
        }
        tableView.deselectRow(at: indexPath, animated: true)
        library.tune(library.channels[shown[indexPath.row]], radio: radio, frequencyOnly: frequencyOnly)
    }

    override func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        if isEditing { syncToolbar() }
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let i = shown[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, done in
            self?.delete([i])
            done(true)
        }
        let edit = UIContextualAction(style: .normal, title: "Edit") { [weak self] _, _, done in
            self?.edit(i)
            done(true)
        }
        edit.backgroundColor = .systemBlue
        return UISwipeActionsConfiguration(actions: [delete, edit])
    }

    // Reorder, only on the whole list (no search).
    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { query.isEmpty }

    override func tableView(_ tableView: UITableView, moveRowAt from: IndexPath, to: IndexPath) {
        guard query.isEmpty, from.row != to.row else { return }
        var list = library.channels
        let c = list.remove(at: from.row)
        list.insert(c, at: to.row)
        library.set(list)
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        navigationController?.setToolbarHidden(!editing, animated: animated)
        syncToolbar()
    }

    private func syncToolbar() {
        let n = tableView.indexPathsForSelectedRows?.count ?? 0
        deleteItem.title = n > 0 ? "Delete (\(n))" : "Delete"
        deleteItem.isEnabled = n > 0
    }

    // MARK: Actions

    @objc private func close() { dismiss(animated: true) }

    @objc private func deleteSelected() {
        let rows = tableView.indexPathsForSelectedRows ?? []
        delete(rows.map { shown[$0.row] })
    }

    private func delete(_ indices: [Int]) {
        let indices = indices.sorted()
        guard !indices.isEmpty else { return }
        let doomed = indices.map { library.channels[$0] }
        let title: String, text: String
        if doomed.count == 1, let c = doomed.first {
            title = "Delete “\(c.name)”?"
            text = "\(Self.khz(c.frequency)) kHz \(Channel.modeName(c.mode))"
        } else {
            title = "Delete \(doomed.count) channels?"
            let names = doomed.prefix(8).map(\.name).joined(separator: ", ")
            text = doomed.count > 8 ? names + ", …" : names
        }
        let a = UIAlertController(title: title, message: text, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            var list = self.library.channels
            guard indices.allSatisfy({ $0 < list.count }), indices.map({ list[$0] }) == doomed else { return }
            for i in indices.reversed() { list.remove(at: i) }
            self.library.set(list)
        })
        present(a, animated: true)
    }

    @objc private func newChannel() {
        guard library.channels.count < ChannelFile.maxChannels else {
            return alert("The list is full", "The radio keeps at most \(ChannelFile.maxChannels) channels.")
        }
        let f = radio.frequency ?? 7_100_000
        let c = Channel(name: library.stations(at: f).first?.name ?? library.newChannelName(), frequency: f,
                        mode: radio.mode ?? .usb, agc: radio.agc ?? .auto,
                        preamp: radio.functions[.preamp] ?? false, attenuator: radio.attenuator ?? false)
        let form = ChannelEditViewController(channel: c, title: "New Channel", frequencyOnly: frequencyOnly) { [weak self] c in
            guard let self else { return }
            self.search.searchBar.text = ""
            self.library.add(c)
            self.reload()
            let row = self.library.channels.count - 1
            if row >= 0, row < self.shown.count {
                self.tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: .middle, animated: true)
            }
        }
        navigationController?.pushViewController(form, animated: true)
    }

    private func edit(_ i: Int) {
        guard i < library.channels.count else { return }
        let old = library.channels[i]
        let form = ChannelEditViewController(channel: old, title: "Edit Channel", frequencyOnly: frequencyOnly) { [weak self] c in
            guard let self else { return }
            var list = self.library.channels
            guard i < list.count, list[i] == old else { return }
            list[i] = c
            self.library.set(list)
        }
        navigationController?.pushViewController(form, animated: true)
    }

    // MARK: Files

    private func importFile() {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: true)
        p.delegate = self
        importing = true
        present(p, animated: true)
    }

    private func exportFile() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("channels.json")
        do {
            try ChannelFile.encode(library.channels).write(to: url, options: .atomic)
        } catch {
            return alert("Cannot export", error.localizedDescription)
        }
        let p = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        p.delegate = self
        importing = false
        present(p, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard importing, let url = urls.first else { return }
        importing = false
        let a = UIAlertController(title: "Replace the channels?",
                                  message: "The list is replaced by \(url.lastPathComponent).", preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.addAction(UIAlertAction(title: "Replace", style: .destructive) { [weak self] _ in
            do {
                let list = try ChannelFile.decode(Data(contentsOf: url))
                self?.library.set(list)
            } catch {
                self?.alert("Cannot import", error.localizedDescription)
            }
        })
        present(a, animated: true)
    }

    private func alert(_ title: String, _ text: String) {
        let a = UIAlertController(title: title, message: text, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .cancel))
        present(a, animated: true)
    }

    // MARK: RadioObserver

    /// The check mark follows the radio.
    func radioDidUpdateFrequency(_ radio: Radio) {
        for cell in tableView.visibleCells {
            guard let p = tableView.indexPath(for: cell), p.row < shown.count else { continue }
            cell.accessoryType = shown[p.row] == currentIndex ? .checkmark : .none
        }
    }
}

/// A channel's fields: name, kHz, mode, AGC, PRE, ATT. Save (in the bar)
/// hands the channel to `onSave` and goes back.
@MainActor
final class ChannelEditViewController: UITableViewController, UITextFieldDelegate {
    private var channel: Channel
    private let frequencyOnly: Bool
    private let onSave: (Channel) -> Void
    private let nameField = UITextField()
    private let khzField = UITextField()
    private let modeButton = UIButton(type: .system)
    private let agcControl = UISegmentedControl(items: ChannelEditViewController.agcs.map(\.title))
    private let preSwitch = UISwitch()
    private let attSwitch = UISwitch()
    private static let agcs: [AGCMode] = [.off, .slow, .fast, .auto]

    init(channel: Channel, title: String, frequencyOnly: Bool, onSave: @escaping (Channel) -> Void) {
        self.channel = channel
        self.frequencyOnly = frequencyOnly
        self.onSave = onSave
        super.init(style: .insetGrouped)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .save, target: self,
                                                            action: #selector(save))
        nameField.text = channel.name
        nameField.placeholder = "Up to \(Channel.nameMax) characters"
        nameField.clearButtonMode = .whileEditing
        nameField.returnKeyType = .next
        nameField.delegate = self
        khzField.text = ChannelsViewController.khz(channel.frequency)
        khzField.keyboardType = .decimalPad
        khzField.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
        modeButton.showsMenuAsPrimaryAction = true
        modeButton.changesSelectionAsPrimaryAction = true
        modeButton.menu = UIMenu(children: OperatingMode.allCases.map { m in
            UIAction(title: m.label, state: m == channel.mode ? .on : .off) { [weak self] _ in self?.channel.mode = m }
        })
        agcControl.selectedSegmentIndex = Self.agcs.firstIndex(of: channel.agc) ?? 3
        preSwitch.isOn = channel.preamp
        attSwitch.isOn = channel.attenuator
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        nameField.becomeFirstResponder()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        khzField.becomeFirstResponder()
        return false
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 6 }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        frequencyOnly ? "In CW and RTTY only the frequency of a channel is used." : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        let label = UILabel()
        label.text = ["Name", "kHz", "Mode", "AGC", "PRE", "ATT"][indexPath.row]
        label.font = .preferredFont(forTextStyle: .body)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: 70).isActive = true
        let control: UIView = [nameField, khzField, modeButton, agcControl, preSwitch, attSwitch][indexPath.row]
        let spacer = UIView()
        let views: [UIView] = control is UISwitch || control is UIButton
            ? [label, spacer, control] : [label, control]
        let row = UIStackView(arrangedSubviews: views)
        row.spacing = 12
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(row)
        let m = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: m.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: m.trailingAnchor),
            row.topAnchor.constraint(equalTo: m.topAnchor),
            row.bottomAnchor.constraint(equalTo: m.bottomAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])
        return cell
    }

    @objc private func save() {
        let n = (nameField.text ?? "").trimmingCharacters(in: .whitespaces)
        let k = Double((khzField.text ?? "").replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
        guard !n.isEmpty, let k, k >= 30, k <= 75_000 else {
            let a = UIAlertController(title: "Cannot save",
                                      message: n.isEmpty ? "The channel needs a name." : "Frequency in kHz, 30 to 75000.",
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .cancel))
            present(a, animated: true)
            return
        }
        channel.name = String(n.prefix(Channel.nameMax))
        channel.frequency = Int((k * 1000).rounded())
        channel.agc = Self.agcs[max(agcControl.selectedSegmentIndex, 0)]
        channel.preamp = preSwitch.isOn
        channel.attenuator = attSwitch.isOn
        onSave(channel)
        navigationController?.popViewController(animated: true)
    }
}
