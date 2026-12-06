import Foundation
import X6100Kit

/// The FT8/FT4/FT2 messages as a list shows them, without the views: one
/// row per message under a separator row for each slot, what we transmit
/// among them, the filter (all, or CQ and what concerns us or the DX
/// station), each sender's flag, country and distance. The iPad's message
/// list draws it (the Mac's FTxMessageList still has its own copy).
@MainActor
public final class FTxMessageLog {
    public struct Info: Sendable {
        public var flag = ""
        public var country = ""
        public var km: Int?
    }

    public enum Row {
        case slot(start: Double, title: String)
        case message(time: Double, decode: FTxDecode, message: FTxMessage, info: Info, isTX: Bool)
    }

    /// How a message row is coloured, as on the radio.
    public enum Kind {
        case separator, tx, toMe, dx, cq, plain
    }

    public static let maxRows = 1500

    public var ownCall = "" { didSet { if ownCall != oldValue { refilter() } } }
    public var ownGrid = "" { didSet { if ownGrid != oldValue { onChange?() } } }
    public var dxCall = "" { didSet { if dxCall != oldValue { refilter() } } }
    /// All messages, or only CQ, yours and the DX station's.
    public var showAll = true { didSet { if showAll != oldValue { refilter() } } }

    /// The rows shown changed (a new slot, a filter).
    public var onChange: (() -> Void)?

    /// Every row received; `rows` is what is shown.
    private var allRows: [Row] = []
    public private(set) var rows: [Row] = []
    /// Locators heard, by call: for the distance of messages without one.
    private var grids: [String: String] = [:]

    public init() {}

    private static let utc: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    public static func utcText(_ time: Double) -> String {
        utc.string(from: Date(timeIntervalSince1970: time))
    }

    // MARK: Content

    /// A slot's messages, under a separator line.
    public func add(_ result: FTxSlotResult, band: String?) {
        let title = "\(Self.utcText(result.slotStart))  \(result.ftxProtocol.name)" + (band.map { "  \($0)" } ?? "")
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

    /// What we transmit, in the list.
    public func addTX(text: String, slotStart: Double, frequency: Int) {
        let d = FTxDecode(text: text, snr: 0, dt: 0, frequency: frequency)
        append([.message(time: slotStart, decode: d, message: FTxMessage(text), info: Info(), isTX: true)])
    }

    /// The rows and locators heard, to put back later.
    public struct Saved {
        fileprivate var rows: [Row]
        fileprivate var grids: [String: String]
    }

    public var saved: Saved { Saved(rows: allRows, grids: grids) }

    public func restore(_ s: Saved) {
        allRows = s.rows
        grids = s.grids
        refilter()
    }

    public func clear() {
        allRows = []
        rows = []
        onChange?()
    }

    private func append(_ new: [Row]) {
        allRows += new
        if allRows.count > Self.maxRows { allRows.removeFirst(allRows.count - Self.maxRows) }
        rows = allRows.filter(isShown)
        onChange?()
    }

    private func refilter() {
        rows = allRows.filter(isShown)
        onChange?()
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

    /// The distance of a message's sender, from its locator or one it sent
    /// earlier (computed again if the own locator came later).
    public func distance(of m: FTxMessage) -> Int? {
        guard !ownGrid.isEmpty, let from = m.from, let g = m.grid ?? grids[FTxMessage.base(from)] else { return nil }
        return Maidenhead.distanceKm(ownGrid, g)
    }

    /// The radio's order: to you first, then the DX station's, then CQ.
    public func kind(of row: Row) -> Kind {
        switch row {
        case .slot: return .separator
        case .message(_, _, let m, _, let isTX):
            if isTX { return .tx }
            if m.isAddressed(to: ownCall) { return .toMe }
            if involvesDX(m) { return .dx }
            if m.kind == .cq { return .cq }
            return .plain
        }
    }
}
