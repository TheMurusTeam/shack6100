import Foundation
import WatchConnectivity
import ShackCore
import X6100Kit

/// The link to the Apple Watch app (PocketWatch): WatchConnectivity's
/// application context, the latest state only, so the Watch finds it as
/// soon as its app opens; and the Watch's commands back, as messages.
///
/// iPhone → Watch, context keys:
///   - "app" ("FT8"… or "" when FT8 is closed), "band", "mode",
///     "bands" and "modes" (the choices, for the Watch's options page),
///     "pw" (RF power 1…100, -1: unknown);
///   - "rows": [["id": the row's key for "answer", "t": "14:30:15",
///     "snr": "-12" / "TX", "msg": text, "c": the sender's flag and country
///     ("🇮🇹 Italy", "" if unknown), "k": "cq" / "me" / "tx" / "dx" /
///     "plain"]], newest first, at most 20, each slot's under a separator
///     row ["k": "sep", "t": "14:30:15"];
///   - the transmitter (WatchStatus): "st" (idle / cqArmed / txCQ /
///     callArmed / txCall / error), "dx", "try", "max", "err", "fix";
///   - "ev" / "evText" / "evID": the latest event for a haptic and a line
///     on the Watch ("logged": QSO in the log, "watchdog": no answer);
///   - "sent": seconds since 1970.
///
/// Watch → iPhone, messages ["cmd": …]: "cq", "halt",
/// "answer" (+ "id"), "band" (+ "name"), "mode" (+ "name"),
/// "waterfall" (+ "on": the Watch's waterfall sheet open or closed),
/// "txHz" (+ "hz"), "hold" (+ "on"), "power" (+ "percent", 1…100),
/// "sync" (the Watch's app came up: the state again, handled here).
///
/// iPhone → Watch while the waterfall sheet is open, messages (not the
/// context: about 4 a second): see `sendWaterfall`.
@MainActor
final class PocketWatchLink: NSObject, WCSessionDelegate {
    static let shared = PocketWatchLink()

    /// Messages sent at most.
    private static let maxRows = 20
    /// What the Watch asks, on the main actor (FT8 open: PocketFT8ViewController).
    var onCommand: ((WatchCommand) -> Void)?

    /// The parts of the context, sent together (the context is replaced
    /// whole each time).
    private var content: [String: Any] = PocketWatchLink.closedContent
    private var status: [String: Any] = WatchStatus().context
    private var event: [String: Any] = [:]

    private static let closedContent: [String: Any] = [
        "app": "", "band": "", "mode": "", "bands": [String](), "modes": [String](), "rows": [[String: Any]](),
    ]

    /// The list changes in bursts (a slot's decodes one by one): one send
    /// a moment after the last change.
    private var pending: DispatchWorkItem?

    /// At launch.
    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// FT8's messages changed.
    func send(log: FTxMessageLog, band: String?, mode: String, bands: [String] = [], modes: [String] = [],
              powerPercent: Int? = nil) {
        // The slots, each with its messages in the list's order.
        var slots: [(time: String, messages: [[String: Any]])] = []
        for row in log.rows {
            switch row {
            case .slot(let start, _):
                slots.append((FTxMessageLog.utcText(start), []))
            case .message(let time, let d, let m, let info, let isTX):
                if slots.isEmpty { slots.append((FTxMessageLog.utcText(time), [])) }
                slots[slots.count - 1].messages.append([
                    "id": Self.rowID(time: time, text: m.text),
                    "t": FTxMessageLog.utcText(time),
                    "snr": isTX ? "TX" : String(format: "%+d", d.snr),
                    "msg": m.text,
                    "c": isTX ? "" : (info.flag.isEmpty ? info.country : "\(info.flag) \(info.country)"),
                    "k": Self.code(log.kind(of: row)),
                ])
            }
        }
        // Newest slot first, its separator on top; at most maxRows messages.
        var rows: [[String: Any]] = []
        var count = 0
        for slot in slots.reversed() where !slot.messages.isEmpty {
            guard count < Self.maxRows else { break }
            rows.append(["k": "sep", "t": slot.time])
            for m in slot.messages.prefix(Self.maxRows - count) { rows.append(m) }
            count += min(slot.messages.count, Self.maxRows - count)
        }
        content = ["app": "FT8", "band": band ?? "", "mode": mode, "bands": bands, "modes": modes, "rows": rows,
                   "pw": powerPercent ?? -1]
        schedule()
    }

    /// The transmitter's state changed.
    func send(status s: WatchStatus) {
        status = s.context
        schedule()
    }

    /// Something to feel on the wrist: "logged" (QSO in the log) or
    /// "watchdog" (stopped, no answer). `text` is the line the Watch shows.
    func send(event name: String, text: String) {
        event = ["ev": name, "evText": text, "evID": UUID().uuidString]
        schedule()
    }

    /// FT8 closed (another app, disconnected): the Watch says so.
    func sendClosed() {
        content = Self.closedContent
        status = WatchStatus().context
        event = [:]
        schedule()
    }

    // MARK: The waterfall

    /// Columns sent per row, over FTx.shownLow…shownHigh (10 Hz each).
    static let waterfallColumns = 280
    /// Rows merged into one sent (the strongest of each column): 15 a
    /// second → 5, enough for a Watch.
    static let waterfallMerge = 3
    /// The row being merged, and how many are in it.
    private var mergedRow: [Float] = []
    private var mergedCount = 0
    /// Rows waiting to go, and the last send.
    private var waterfallRows: [UInt8] = []
    private var waterfallCount = 0
    private var waterfallSent = 0.0

    /// New waterfall rows (the Watch's sheet is open): resampled to
    /// `waterfallColumns` (the strongest under each), merged 3 by 3 (5 rows
    /// a second), 0…255, sent about 4 times a second with the markers and the controls:
    ///   ["wf": Data (rows × cols bytes, oldest first), "cols", "lo", "hi",
    ///    "tx": TX Hz, "rx": the DX station's Hz (-1: none), "sig": signal
    ///    width Hz, "hold": Bool, "pw": RF power percent (-1: unknown)].
    func sendWaterfall(_ rows: [AudioWaterfall.Row], txHz: Int, rxHz: Int?, signalHz: Int,
                       holdFreq: Bool, powerPercent: Int?) {
        let n = Self.waterfallColumns
        for row in rows {
            let v = row.values
            guard !v.isEmpty else { continue }
            if mergedRow.count != n { mergedRow = Array(repeating: 0, count: n); mergedCount = 0 }
            for c in 0..<n {
                let a = c * v.count / n
                let b = max((c + 1) * v.count / n, a + 1)
                var m = mergedRow[c]
                for i in a..<min(b, v.count) { m = max(m, v[i]) }
                mergedRow[c] = m
            }
            mergedCount += 1
            guard mergedCount >= Self.waterfallMerge else { continue }
            for m in mergedRow { waterfallRows.append(UInt8(max(0, min(255, (m * 255).rounded())))) }
            mergedRow = Array(repeating: 0, count: n)
            mergedCount = 0
            waterfallCount += 1
        }
        let now = Date().timeIntervalSince1970
        guard waterfallCount > 0, now - waterfallSent >= 0.25 else { return }
        let message: [String: Any] = [
            "wf": Data(waterfallRows), "cols": n, "lo": FTx.shownLow, "hi": FTx.shownHigh,
            "tx": txHz, "rx": rxHz ?? -1, "sig": signalHz, "hold": holdFreq, "pw": powerPercent ?? -1,
        ]
        waterfallRows = []
        waterfallCount = 0
        waterfallSent = now
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else { return }
        s.sendMessage(message, replyHandler: nil, errorHandler: nil)
    }

    /// The waterfall stopped: what was waiting is dropped.
    func stopWaterfall() {
        waterfallRows = []
        waterfallCount = 0
        mergedRow = []
        mergedCount = 0
    }

    /// A message row's key: its time to the millisecond and its text.
    static func rowID(time: Double, text: String) -> String {
        "\(Int((time * 1000).rounded()))|\(text)"
    }

    private static func code(_ k: FTxMessageLog.Kind) -> String {
        switch k {
        case .cq: return "cq"
        case .toMe: return "me"
        case .tx: return "tx"
        case .dx: return "dx"
        case .separator, .plain: return "plain"
        }
    }

    private func schedule() {
        pending?.cancel()
        var parts = content
        parts.merge(status) { _, new in new }
        parts.merge(event) { _, new in new }
        let snapshot = parts
        let work = DispatchWorkItem {
            var context = snapshot
            context["sent"] = Date().timeIntervalSince1970
            let s = WCSession.default
            guard WCSession.isSupported(), s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else { return }
            try? s.updateApplicationContext(context)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // MARK: WCSessionDelegate

    /// Activated: the Watch gets the iPhone's state now ("closed" unless
    /// FT8 is open): the context it kept may be from an app that ended in
    /// FT8 (quit, killed, a new build) and never said it closed.
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        guard activationState == .activated else { return }
        Task { @MainActor in self.schedule() }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    /// Another Watch chosen on the iPhone: activate again for it.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    /// The Watch app installed, removed or the Watch changed: the state
    /// again (it is sent only while the Watch app is installed).
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.schedule() }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if message["cmd"] as? String == "sync" {
            Task { @MainActor in self.schedule() }
            return
        }
        guard let command = WatchCommand(message) else { return }
        Task { @MainActor in self.onCommand?(command) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        if message["cmd"] as? String == "sync" {
            replyHandler(["ok": true])
            Task { @MainActor in self.schedule() }
            return
        }
        let command = WatchCommand(message)
        replyHandler(["ok": command != nil])
        guard let command else { return }
        Task { @MainActor in self.onCommand?(command) }
    }
}

/// A command from the Watch.
enum WatchCommand: Sendable, Equatable {
    case callCQ
    case halt
    /// Answer the sender of this row (PocketWatchLink.rowID).
    case answer(id: String)
    case band(String)
    case mode(String)
    /// The Watch's waterfall sheet opened or closed: stream or stop.
    case waterfall(Bool)
    case txHz(Int)
    case holdFreq(Bool)
    case power(Int)

    nonisolated init?(_ message: [String: Any]) {
        switch message["cmd"] as? String {
        case "cq": self = .callCQ
        case "halt": self = .halt
        case "answer":
            guard let id = message["id"] as? String else { return nil }
            self = .answer(id: id)
        case "band":
            guard let name = message["name"] as? String else { return nil }
            self = .band(name)
        case "mode":
            guard let name = message["name"] as? String else { return nil }
            self = .mode(name)
        case "waterfall":
            guard let on = message["on"] as? Bool else { return nil }
            self = .waterfall(on)
        case "txHz":
            guard let hz = message["hz"] as? Int else { return nil }
            self = .txHz(hz)
        case "hold":
            guard let on = message["on"] as? Bool else { return nil }
            self = .holdFreq(on)
        case "power":
            guard let p = message["percent"] as? Int else { return nil }
            self = .power(p)
        default: return nil
        }
    }
}

/// What the Watch's button and label show about the transmitter.
struct WatchStatus: Equatable {
    enum State: String {
        /// Not transmitting: the button calls CQ, rows can be tapped.
        case idle
        /// CQ on, waiting for our slot.
        case cqArmed
        /// Sending CQ now.
        case txCQ
        /// In a QSO with `dx`, waiting for our slot.
        case callArmed
        /// Sending to `dx` now.
        case txCall
        /// Can't transmit: `error` says why, `fix` what to do.
        case error
    }

    var state: State = .idle
    var dx = ""
    /// Times the current message has gone out, and the limit (FTxQSO).
    var tries = 0
    var maxTries = 0
    var error = ""
    var fix = ""

    var context: [String: Any] {
        ["st": state.rawValue, "dx": dx, "try": tries, "max": maxTries, "err": error, "fix": fix]
    }
}
