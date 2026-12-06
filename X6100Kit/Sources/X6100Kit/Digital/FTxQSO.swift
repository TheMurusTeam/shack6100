/// An FT8/FT4/FT2 QSO: the six standard messages and, with Auto on, the
/// sequence that moves from one to the next as the other station answers,
/// as WSJT-X does.
///
///   Tx1  DX MYCALL GRID      (answering a CQ)
///   Tx2  DX MYCALL -12       (the report: answering a call to my CQ)
///   Tx3  DX MYCALL R-12      (report received, and mine)
///   Tx4  DX MYCALL RR73      (all received)
///   Tx5  DX MYCALL 73
///   Tx6  CQ MYCALL GRID
///
/// With a non-standard own call (1KO125, PJ4/K1ABC) the messages follow
/// WSJT-X and the firmware: "CQ MYCALL" and "<DX> MYCALL [RR73|73]" go as
/// type 4 with the call in plain text; the reports go with the call as a
/// hash; no grid.
///
/// The QSO is over after sending RR73 or 73: transmitting stops.
public struct FTxQSO: Equatable, Sendable {
    public enum Step: Int, CaseIterable, Sendable {
        case tx1 = 1, tx2, tx3, tx4, tx5, tx6
    }

    public var myCall: String {
        didSet { myCallIsStandard = FTxCodec.isStandard(call: myCall) }
    }
    /// 4 characters (a longer locator is cut).
    public var myGrid: String
    /// False for a non-standard own call (see above).
    public private(set) var myCallIsStandard: Bool

    /// The other station (nil: calling CQ or nothing).
    public private(set) var dxCall: String?
    public private(set) var dxGrid: String?
    /// The report I send: their SNR as I hear them.
    public private(set) var reportSent: Int?
    /// The report they sent me ("-12"), for the log.
    public private(set) var reportReceived: String?
    /// What is being sent (nil: nothing).
    public private(set) var step: Step?
    /// Transmit in odd slots (the second of each pair).
    public private(set) var txOdd = false
    /// Sent RR73 or 73: transmitting stops after it.
    public private(set) var isFinished = false
    /// Times the current message has gone out.
    public private(set) var repeats = 0

    /// Stop after sending the same message this many times unanswered.
    public static let maxRepeats = 8

    public init(myCall: String, myGrid: String) {
        self.myCall = myCall.uppercased()
        self.myGrid = String(myGrid.uppercased().prefix(4))
        myCallIsStandard = FTxCodec.isStandard(call: myCall)
    }

    // MARK: Messages

    public static func report(_ snr: Int) -> String {
        let r = min(max(snr, -30), 49)
        let digits = abs(r) < 10 ? "0\(abs(r))" : "\(abs(r))"
        return (r < 0 ? "-" : "+") + digits
    }

    /// The text of a step ("" if it needs a DX call and there is none).
    public func text(of s: Step) -> String {
        let std = myCallIsStandard
        if s == .tx6 { return ["CQ", myCall, std ? myGrid : ""].filter { !$0.isEmpty }.joined(separator: " ") }
        guard let dx = dxCall else { return "" }
        let r = Self.report(reportSent ?? -10)
        switch s {
        case .tx1: return std ? [dx, myCall, myGrid].filter { !$0.isEmpty }.joined(separator: " ") : "<\(dx)> \(myCall)"
        case .tx2: return "\(dx) \(myCall) \(r)"
        case .tx3: return "\(dx) \(myCall) R\(r)"
        case .tx4: return std ? "\(dx) \(myCall) RR73" : "<\(dx)> \(myCall) RR73"
        case .tx5: return std ? "\(dx) \(myCall) 73" : "<\(dx)> \(myCall) 73"
        case .tx6: return ""
        }
    }

    /// What goes out now ("" if nothing).
    public var currentText: String { step.map(text(of:)) ?? "" }

    // MARK: Starting

    /// Call CQ in the slots of parity `odd`.
    public mutating func callCQ(odd: Bool) {
        dxCall = nil
        dxGrid = nil
        reportSent = nil
        reportReceived = nil
        txOdd = odd
        set(.tx6)
    }

    /// The user picked a message (double-click): answer its sender in the
    /// other slots. `snr` is how I hear them, `odd` the parity of the slot
    /// it was heard in.
    public mutating func answer(_ m: FTxMessage, snr: Int, odd: Bool) {
        guard let from = m.from, from != "<...>", !m.isSent(by: myCall) else { return }
        dxGrid = m.grid ?? (dxCall == from ? dxGrid : nil)
        if dxCall != from { reportReceived = nil }
        dxCall = from
        reportSent = snr
        if m.isAddressed(to: myCall), let r = Self.report(in: m) { reportReceived = r }
        txOdd = !odd
        if m.isAddressed(to: myCall) {
            set(reply(to: m) ?? .tx1)
        } else {
            set(.tx1)
        }
    }

    /// Chosen by hand (the message popup).
    public mutating func choose(_ s: Step) {
        set(s)
    }

    /// Stop: nothing to send.
    public mutating func clear() {
        step = nil
        isFinished = false
        repeats = 0
    }

    // MARK: Auto sequence

    /// A message heard in a slot of parity `odd`. With `auto` on, a reply
    /// to me moves the sequence on. Returns true if the step changed.
    @discardableResult
    public mutating func heard(_ m: FTxMessage, snr: Int, odd: Bool, auto: Bool) -> Bool {
        guard auto, !isFinished, step != nil, m.isAddressed(to: myCall), let from = m.from else { return false }
        if step == .tx6 {
            // Someone answered my CQ: work them.
            dxCall = from
            dxGrid = m.grid
            reportSent = snr
            reportReceived = Self.report(in: m)
            txOdd = !odd
            guard let next = reply(to: m) else { return false }
            set(next)
            return true
        }
        guard let dx = dxCall, m.isSent(by: dx) else { return false }
        if let g = m.grid { dxGrid = g }
        reportSent = reportSent ?? snr
        if let r = Self.report(in: m) { reportReceived = r }
        if m.extra == "73" {
            // They said goodbye: done if I already did, else my 73.
            if step == .tx4 || step == .tx5 {
                step = nil
                isFinished = true
            } else {
                set(.tx5)
            }
            return true
        }
        guard let next = reply(to: m), next != step else { return false }
        set(next)
        return true
    }

    /// The report in a message ("-12", "R+05" → "+05"), if any.
    static func report(in m: FTxMessage) -> String? {
        guard var e = m.extra else { return nil }
        if e.hasPrefix("R"), e.count > 1, e.dropFirst().first.map({ $0 == "+" || $0 == "-" }) == true { e.removeFirst() }
        guard e.count >= 2, e.first == "+" || e.first == "-", Int(e.dropFirst()) != nil else { return nil }
        return e
    }

    /// The answer to a message from the DX station to me.
    private func reply(to m: FTxMessage) -> Step? {
        guard let extra = m.extra else { return .tx2 }           // "MYCALL DX": as a grid
        if m.grid != nil { return .tx2 }                         // they call me: report
        if extra == "RR73" || extra == "RRR" { return .tx5 }
        if extra == "73" { return .tx5 }
        if extra.hasPrefix("R+") || extra.hasPrefix("R-") { return .tx4 }
        if extra.hasPrefix("+") || extra.hasPrefix("-") { return .tx3 }
        return nil
    }

    // MARK: Transmitting

    /// A transmission of the current step went out. Returns false when
    /// transmitting should stop (QSO over, or no answer for too long).
    public mutating func sent() -> Bool {
        guard let s = step else { return false }
        repeats += 1
        if s == .tx4 || s == .tx5 {
            isFinished = true
            return false
        }
        return repeats < Self.maxRepeats
    }

    private mutating func set(_ s: Step) {
        if s != step { repeats = 0 }
        step = s
        isFinished = false
    }
}
