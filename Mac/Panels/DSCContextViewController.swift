import AppKit
import ShackCore
import X6100Kit

/// Context panel of the DSC app (listening only). The scope takes the left
/// half of its row (MainWindowController); this panel covers the area from
/// the scope's top down: the calls on the right, from the top; under the
/// scope the channel and the selected call in full.
///
/// The decoder is the 1KO125 firmware's (X6100Kit DSCLib). While it is open
/// the radio is in USB-D with DSP off and a 400–1600 Hz filter, the dial
/// 1 kHz below the channel
/// (tones at 915 and 1085 Hz, marked on the spectrum), scope zoom 4×; the
/// radio bar locks tuning. On leaving everything goes back.
///
/// Station names: ~/Library/Application Support/X6100/dsc_ships.bin if you
/// put one there (same format), else the app's dsc_ships.bin.
///
/// XIB: DSCContextViewController.xib (1004 × 564; leave the top left
/// 498 × 158 empty: the scope is there)
///   - channelPopup: NSPopUpButton → channelChanged(_:)  (filled in code)
///   - clearButton:  NSButton → clearCalls(_:)  (optional)
///   - filterPopup:  NSPopUpButton → filterChanged(_:): which calls are
///                   shown, as the radio (filled in code)
///   - detailFrame:  NSView where the call in full is built in code
///   - listFrame:    NSView where the calls are built in code
final class DSCContextViewController: PanelViewController {
    @IBOutlet weak var channelPopup: NSPopUpButton?
    @IBOutlet weak var clearButton: NSButton?
    @IBOutlet weak var filterPopup: NSPopUpButton?
    @IBOutlet weak var detailFrame: NSView?
    @IBOutlet weak var listFrame: NSView?

    static let radioMode = OperatingMode.usbData
    static let scopeZoom = 4
    /// Receive filter: the tones (915 and 1085 Hz, ±50 Hz of tuning error,
    /// the 100 Bd keying) need about 800–1200 Hz; 400–1600 leaves room for
    /// the filter's slopes and keeps strong signals nearby out of the AGC.
    static let filter = FilterEdges(low: 400, high: 1600)
    /// Acknowledgements are linked to calls up to this old (s).
    static let replyWindow = 30.0 * 60

    private var receiver: DSCReceiver?
    private let list = DSCCallList()
    private let detail = DSCDetailView()
    private var channelHz: Int
    private var zoomBefore: Int?
    private var closed = false

    private enum Key {
        static let channel = "DSCChannel"
        static let filter = "DSCFilter"
    }

    override init() {
        let saved = UserDefaults.standard.integer(forKey: Key.channel)
        let all = DSCChannels.groups.flatMap { $0.channels.map(\.hz) }
        channelHz = all.contains(saved) ? saved : 8_414_500
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("Panels are created in code")
    }

    /// The calls, kept while another app is shown, until quitting.
    private static var savedEntries: [DSCEntry] = []
    /// The calls on disk (the newest 200): the first time DSC opens after
    /// launch, the newest 50 are shown. Clear empties the list, not the file.
    private static let archive = DSCArchive()
    private static var archiveShown = false
    private static var savedSelection: Int?
    private static let maxSaved = 500

    override func viewDidLoad() {
        super.viewDidLoad()
        // The ships list is big: opened off the main thread. A list of your
        // own comes first (as /mnt/dsc/ships.bin on the radio).
        if let path = Self.personalDatabase ?? Bundle.main.path(forResource: "dsc_ships", ofType: "bin") {
            DispatchQueue.global(qos: .utility).async { DSCStations.openDatabase(path: path) }
        }
        fillChannelPopup()
        if let f = listFrame { list.install(in: f) }
        if let f = detailFrame { detail.install(in: f) }
        list.onSelect = { [weak self] e in self?.detail.show(e) }
        list.filter = DSCCallList.Filter(rawValue: UserDefaults.standard.integer(forKey: Key.filter)) ?? .all
        if let p = filterPopup {
            p.removeAllItems()
            for f in DSCCallList.Filter.allCases {
                p.addItem(withTitle: f.title)
                p.lastItem?.tag = f.rawValue
            }
            p.selectItem(withTag: list.filter.rawValue)
            p.toolTip = "Distress and urgency calls are always shown"
        }
        updateEmptyText()
        if !Self.archiveShown {
            Self.archiveShown = true
            Self.savedEntries = Self.archive.newest
        }
        for e in Self.savedEntries.reversed() { list.add(e) }
        if let id = Self.savedSelection, Self.savedEntries.contains(where: { $0.call.id == id }) { list.select(id) }

        let receiver = DSCReceiver { [weak self] call in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.received(call) }
            }
        }
        receiver.channelHz = channelHz
        receiver.nextNumber = max(Self.savedEntries.map(\.call.id).max() ?? 0, Self.archive.maxID) + 1
        self.receiver = receiver
        radio.audio.setSink { samples in
            receiver.process(samples, time: Date().timeIntervalSince1970)
        }

        AppModel.shared.session.enter(mode: Self.radioMode, filter: Self.filter)
        zoomBefore = radio.scopeZoom
        radio.setScopeZoom(Self.scopeZoom)
        tune()
    }

    override func panelWillClose() {
        guard !closed else { return }
        closed = true
        radio.audio.setSink(nil)
        Self.savedEntries = Array(list.entries.prefix(Self.maxSaved))
        Self.savedSelection = list.selectedID
        AppModel.shared.scopeMarkers = []
        if let z = zoomBefore, z != Self.scopeZoom { radio.setScopeZoom(z) }
        AppModel.shared.session.exit()
    }

    /// ~/Library/Application Support/X6100/dsc_ships.bin, if there is one:
    /// your own list (made with the firmware's src/dsc/make_ships_db.py),
    /// read in place of the app's.
    static var personalDatabase: String? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let path = dir.appendingPathComponent("X6100/dsc_ships.bin").path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    // MARK: Channel

    private func fillChannelPopup() {
        guard let p = channelPopup else { return }
        p.autoenablesItems = false
        p.removeAllItems()
        let menu = p.menu ?? NSMenu()
        for (gi, g) in DSCChannels.groups.enumerated() {
            if gi > 0 { menu.addItem(.separator()) }
            let header = NSMenuItem(title: g.title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            header.attributedTitle = NSAttributedString(string: g.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: g.section == .distress ? DSCStyle.color(.distress) : NSColor.secondaryLabelColor])
            menu.addItem(header)
            for ch in g.channels {
                let item = NSMenuItem(title: "\(DSCStyle.khz(ch.hz)) kHz  \(ch.label)", action: nil, keyEquivalent: "")
                item.tag = ch.hz
                item.indentationLevel = 1
                menu.addItem(item)
            }
        }
        p.menu = menu
        selectChannelItem()
    }

    /// The same frequency is in several groups: the first is selected.
    private func selectChannelItem() {
        guard let p = channelPopup else { return }
        if let item = p.itemArray.first(where: { $0.tag == channelHz && $0.isEnabled }) { p.select(item) }
    }

    @IBAction func channelChanged(_ sender: NSPopUpButton) {
        let hz = sender.selectedItem?.tag ?? 0
        guard hz > 0, hz != channelHz else { return }
        receiver?.flush()
        channelHz = hz
        receiver?.channelHz = hz
        UserDefaults.standard.set(hz, forKey: Key.channel)
        tune()
    }

    @IBAction func filterChanged(_ sender: NSPopUpButton) {
        list.filter = DSCCallList.Filter(rawValue: sender.selectedTag()) ?? .all
        UserDefaults.standard.set(list.filter.rawValue, forKey: Key.filter)
    }

    @IBAction func clearCalls(_ sender: Any?) {
        list.clear()
        Self.savedEntries = []
        Self.savedSelection = nil
        updateEmptyText()
    }

    private func tune() {
        let dial = DSCChannels.dialHz(channel: channelHz)
        if radio.frequency != dial { radio.setFrequency(dial) }
        let half = Int(DSCReceiver.shift / 2)
        AppModel.shared.scopeMarkers = [channelHz - half, channelHz + half]
        selectChannelItem()
        updateEmptyText()
    }

    private func updateEmptyText() {
        list.emptyText = "Listening on \(DSCStyle.khz(channelHz)) kHz – no calls yet"
    }

    // MARK: Calls

    private func received(_ call: DSCCall) {
        guard !closed else { return }
        var e = DSCEntry(call: call)
        // An acknowledgement (EOS 122): the call it answers, the latest from
        // its destination to its sender in the last 30 minutes.
        if call.endOfSequence == 122 {
            for o in list.entries where call.time - o.call.time <= Self.replyWindow {
                guard o.answeredBy == nil, o.call.endOfSequence != 122,
                      Self.idMatch(o.call.fromID, call.toID), Self.idMatch(o.call.toID, call.fromID) else { continue }
                var answered = o
                answered.answeredBy = call.id
                e.replyTo = o.call.id
                list.update(answered)
                Self.archive.update(answered)
                break
            }
        }
        list.add(e)
        Self.archive.add(e)
    }

    /// Two MMSIs that may be the same ('?': an unreadable digit).
    static func idMatch(_ a: String, _ b: String) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        return zip(a, b).allSatisfy { $0 == $1 || $0 == "?" || $1 == "?" }
    }

    // MARK: RadioObserver

    override func radioDidUpdateFrequency(_ radio: Radio) {
        // Tuned elsewhere (the radio's knob): show no channel.
        if radio.frequency != DSCChannels.dialHz(channel: channelHz) { channelPopup?.select(nil) } else { selectChannelItem() }
    }
}
