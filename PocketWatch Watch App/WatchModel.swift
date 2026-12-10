import Foundation
import Combine
import WatchConnectivity
import WatchKit

/// The link to the iPhone (Pocket, PocketWatchLink). From the iPhone,
/// WatchConnectivity's application context: FT8's band, mode and newest
/// messages, the transmitter's state, the latest event. To the iPhone,
/// commands as messages: CQ, Halt, answer a row, band, mode.
final class WatchModel: NSObject, ObservableObject, WCSessionDelegate {
    nonisolated struct Row: Identifiable, Equatable, Sendable {
        let id: Int
        /// The iPhone's key for this message ("answer"), "" for separators.
        let key: String
        let time: String
        let snr: String
        let text: String
        /// The sender's flag and country ("🇮🇹 Italy"), "" if unknown.
        let country: String
        /// "cq", "me" (to you), "tx" (yours), "dx" (the DX station), "plain";
        /// "sep": a slot's separator (only `time`).
        let kind: String

        /// A CQ or a call to me: the rows that can be answered.
        var canAnswer: Bool { !key.isEmpty && (kind == "cq" || kind == "me") }
    }

    /// The transmitter, as the iPhone sees it (WatchStatus there).
    nonisolated enum TX: String, Sendable {
        case idle, cqArmed, txCQ, callArmed, txCall, error
    }

    /// What the iPhone shows: FT8 open there, its band and mode, the rows,
    /// the transmitter.
    nonisolated struct State: Equatable, Sendable {
        var app = ""
        var band = ""
        var mode = ""
        var bands: [String] = []
        var modes: [String] = []
        /// RF power 1…100 (0.1…10 W), nil: unknown.
        var power: Int?
        var rows: [Row] = []
        var tx = TX.idle
        var dx = ""
        var tries = 0
        var maxTries = 0
        var error = ""
        var fix = ""
        var eventID = ""
        var event = ""
        var eventText = ""
        var sent: Date?
    }

    /// The iPhone's FT8 waterfall, while its page shows (WaterfallPage).
    nonisolated struct Waterfall: Equatable, Sendable {
        /// Columns per row, over `lo`…`hi` Hz.
        var cols = 0
        var lo = 200
        var hi = 3000
        /// 0…255 per column, rows oldest first.
        var bytes: [UInt8] = []
        var tx = 1500
        /// The DX station's audio frequency (nil: none).
        var rx: Int?
        /// The signal's width (Hz): the TX marker's.
        var sig = 50
        var hold = false
        /// RF power 1…100 (0.1…10 W), nil: unknown.
        var power: Int?

        var rows: Int { cols > 0 ? bytes.count / cols : 0 }
    }

    /// Rows kept: 5 a second, about 16 s (an FT8 slot and a bit).
    static let waterfallRows = 80

    @Published private(set) var state = State()
    @Published private(set) var waterfall = Waterfall()
    /// The iPhone answers messages now.
    @Published private(set) var isReachable = false {
        didSet {
            updateAway()
            // Reachable again: the iPhone's state now, not the kept one.
            if isReachable, !oldValue { requestSync() }
        }
    }
    /// "iPhone unreachable" is shown: only with the app active (dimmed or
    /// down, WatchConnectivity calls the iPhone unreachable though the
    /// context keeps coming), and no update from it for a while.
    @Published private(set) var iPhoneAway = false
    /// The app is active (ContentView, from the scene phase).
    @Published private(set) var isActive = true
    /// The last context from the iPhone arrived (FT8 open there sends at
    /// least every slot).
    private var lastContext = Date.distantPast
    private static let contextFresh: TimeInterval = 30
    /// While active and not reachable: read the reachability again every
    /// 2 s (at launch it comes a moment after activation, and its change
    /// is not always reported).
    private var reachabilityPoll: Task<Void, Never>?
    /// The latest event's line ("QSO with … logged"), for a few seconds.
    @Published private(set) var eventLine: String?

    /// The last event seen: each one is felt once.
    private var lastEventID: String?
    private var eventClear: Task<Void, Never>?

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: Active or not

    /// The scene phase changed: active again, the reachability read now.
    func setActive(_ active: Bool) {
        isActive = active
        if active {
            isReachable = WCSession.default.activationState == .activated && WCSession.default.isReachable
        }
        updateAway()
        pollReachability()
    }

    private func updateAway() {
        let fresh = Date().timeIntervalSince(lastContext) < Self.contextFresh
        let away = isActive && !isReachable && !fresh
        if away != iPhoneAway { iPhoneAway = away }
    }

    private func pollReachability() {
        reachabilityPoll?.cancel()
        guard isActive, !isReachable else { return }
        reachabilityPoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                let s = WCSession.default
                self.isReachable = s.activationState == .activated && s.isReachable
                self.updateAway()
                if self.isReachable || !self.isActive { return }
            }
        }
    }

    /// Asks the iPhone for its state (a quiet band may send nothing for a
    /// while).
    private func requestSync() {
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else { return }
        s.sendMessage(["cmd": "sync"], replyHandler: { _ in }, errorHandler: nil)
    }

    // MARK: Commands

    func callCQ() { send(["cmd": "cq"]) }
    func halt() { send(["cmd": "halt"]) }
    func answer(_ row: Row) {
        guard row.canAnswer else { return }
        send(["cmd": "answer", "id": row.key])
    }
    func chooseBand(_ name: String) { send(["cmd": "band", "name": name]) }
    func chooseMode(_ name: String) { send(["cmd": "mode", "name": name]) }

    // The waterfall sheet: stream while open, and its controls.
    /// Quietly: no click, and nothing said if the iPhone is away (the
    /// page shows it is waiting).
    func setWaterfall(_ on: Bool) {
        guard on != waterfallOn || !on else { return }
        waterfallOn = on
        if !on { waterfall.bytes = [] }
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else {
            waterfallOn = false
            return
        }
        s.sendMessage(["cmd": "waterfall", "on": on], replyHandler: { _ in }, errorHandler: { [weak self] _ in
            Task { @MainActor in self?.waterfallOn = false }
        })
    }
    private var waterfallOn = false
    func setTXHz(_ hz: Int) { send(["cmd": "txHz", "hz": hz], click: false) }
    func setHoldFreq(_ on: Bool) { send(["cmd": "hold", "on": on]) }
    func setPower(_ percent: Int) { send(["cmd": "power", "percent": percent], click: false) }

    private func send(_ message: [String: Any], click: Bool = true) {
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else {
            unreachable()
            return
        }
        if click { WKInterfaceDevice.current().play(.click) }
        s.sendMessage(message, replyHandler: { _ in }, errorHandler: { [weak self] _ in
            Task { @MainActor in self?.unreachable() }
        })
    }

    private func unreachable() {
        isReachable = WCSession.default.isReachable
        WKInterfaceDevice.current().play(.failure)
        showEvent("iPhone unreachable")
    }

    // MARK: From the iPhone

    // nonisolated: the delegate calls it off the main thread (the target's
    // default isolation is the main actor).
    private nonisolated static func state(from c: [String: Any]) -> State {
        let rows = (c["rows"] as? [[String: Any]] ?? []).enumerated().map { i, r in
            Row(id: i, key: r["id"] as? String ?? "", time: r["t"] as? String ?? "",
                snr: r["snr"] as? String ?? "", text: r["msg"] as? String ?? "",
                country: r["c"] as? String ?? "", kind: r["k"] as? String ?? "plain")
        }
        var s = State()
        s.app = c["app"] as? String ?? ""
        s.band = c["band"] as? String ?? ""
        s.mode = c["mode"] as? String ?? ""
        s.bands = c["bands"] as? [String] ?? []
        s.modes = c["modes"] as? [String] ?? []
        s.power = (c["pw"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
        s.rows = rows
        s.tx = TX(rawValue: c["st"] as? String ?? "") ?? .idle
        s.dx = c["dx"] as? String ?? ""
        s.tries = c["try"] as? Int ?? 0
        s.maxTries = c["max"] as? Int ?? 0
        s.error = c["err"] as? String ?? ""
        s.fix = c["fix"] as? String ?? ""
        s.eventID = c["evID"] as? String ?? ""
        s.event = c["ev"] as? String ?? ""
        s.eventText = c["evText"] as? String ?? ""
        s.sent = (c["sent"] as? Double).map { Date(timeIntervalSince1970: $0) }
        return s
    }

    /// `initial`: the context found at launch; its event is old news, not felt.
    private nonisolated func show(_ c: [String: Any], initial: Bool) {
        let s = Self.state(from: c)
        Task { @MainActor in self.apply(s, initial: initial) }
    }

    /// The context kept from before is old news past this: FT8 then is not
    /// FT8 now (the iPhone sends at least every slot while it is open).
    private static let keptContextAge: TimeInterval = 60

    private func apply(_ s: State, initial: Bool) {
        var s = s
        if initial, !s.app.isEmpty,
           s.sent.map({ Date().timeIntervalSince($0) > Self.keptContextAge }) ?? true {
            s.app = ""
            s.rows = []
        }
        state = s
        if !s.app.isEmpty, let sent = s.sent, Date().timeIntervalSince(sent) < Self.contextFresh {
            lastContext = Date()
        }
        updateAway()
        guard !s.eventID.isEmpty, s.eventID != lastEventID else { return }
        let first = lastEventID == nil && initial
        lastEventID = s.eventID
        guard !first else { return }
        switch s.event {
        case "logged": WKInterfaceDevice.current().play(.success)
        case "watchdog": WKInterfaceDevice.current().play(.failure)
        default: WKInterfaceDevice.current().play(.notification)
        }
        showEvent(s.eventText)
    }

    private func showEvent(_ text: String) {
        eventClear?.cancel()
        eventLine = text
        eventClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.eventLine = nil
        }
    }

    /// Waterfall rows and markers from the iPhone (PocketWatchLink.sendWaterfall).
    private nonisolated static func waterfallPart(from m: [String: Any]) -> Waterfall? {
        guard let data = m["wf"] as? Data, let cols = m["cols"] as? Int, cols > 0 else { return nil }
        var w = Waterfall()
        w.cols = cols
        w.lo = m["lo"] as? Int ?? 200
        w.hi = m["hi"] as? Int ?? 3000
        w.bytes = [UInt8](data)
        w.tx = m["tx"] as? Int ?? 1500
        w.rx = (m["rx"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
        w.sig = m["sig"] as? Int ?? 50
        w.hold = m["hold"] as? Bool ?? false
        w.power = (m["pw"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
        return w
    }

    private func add(_ part: Waterfall) {
        var w = part
        if waterfall.cols == part.cols { w.bytes = waterfall.bytes + part.bytes }
        let most = Self.waterfallRows * w.cols
        if w.bytes.count > most { w.bytes.removeFirst(w.bytes.count - most) }
        waterfall = w
    }

    private nonisolated func reachabilityChanged(_ session: WCSession) {
        let r = session.isReachable
        Task { @MainActor in
            self.isReachable = r
            self.pollReachability()
        }
    }

    // MARK: WCSessionDelegate

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        show(session.receivedApplicationContext, initial: true)
        reachabilityChanged(session)
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        show(applicationContext, initial: false)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let part = Self.waterfallPart(from: message) else { return }
        Task { @MainActor in self.add(part) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        reachabilityChanged(session)
    }
}
