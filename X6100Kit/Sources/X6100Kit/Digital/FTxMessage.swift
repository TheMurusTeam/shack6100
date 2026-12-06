/// What an FT8/FT4/FT2 message says, read from its text: enough to colour
/// the list, put stations on the map and answer them.
public struct FTxMessage: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// "CQ [modifier] CALL [GRID]"
        case cq
        /// "TO FROM [extra]": a call, a report, RR73…
        case directed
        /// Anything else (free text, telemetry).
        case other
    }

    public let text: String
    public let kind: Kind
    /// CQ modifier ("DX", "POTA", "EU"…), nil if none.
    public let modifier: String?
    /// Who the message is for (nil for CQ and other).
    public let to: String?
    /// Who sent it.
    public let from: String?
    /// A Maidenhead locator (4 characters) if the message carries one.
    public let grid: String?
    /// What follows the calls: grid, report ("-12", "R+03"), RRR, RR73, 73.
    public let extra: String?

    public init(_ text: String) {
        self.text = text
        let words = text.split(separator: " ").map(String.init)
        var kind = Kind.other
        var modifier: String?, to: String?, from: String?, grid: String?, extra: String?

        if words.first == "CQ", words.count >= 2 {
            kind = .cq
            var i = 1
            if words.count >= 3, !Self.looksLikeCall(words[1]) || Self.isModifier(words[1]) && Self.looksLikeCall(words[2]) {
                modifier = words[1]
                i = 2
            }
            from = Self.bare(words[i])
            if words.count > i + 1 {
                extra = words[(i + 1)...].joined(separator: " ")
                if Self.isGrid(words[i + 1]) { grid = words[i + 1] }
            }
        } else if words.count >= 2, Self.looksLikeCall(words[0]), Self.looksLikeCall(words[1]) {
            kind = .directed
            to = Self.bare(words[0])
            from = Self.bare(words[1])
            if words.count > 2 {
                extra = words[2...].joined(separator: " ")
                if Self.isGrid(words[2]) { grid = words[2] }
            }
        }
        self.kind = kind
        self.modifier = modifier
        self.to = to
        self.from = from
        self.grid = grid
        self.extra = extra
    }

    /// Is this message for `call`? (Calls compare without /P and the like.)
    public func isAddressed(to call: String) -> Bool {
        guard let to, !call.isEmpty else { return false }
        return Self.base(to) == Self.base(call)
    }

    /// Sent by `call`?
    public func isSent(by call: String) -> Bool {
        guard let from, !call.isEmpty else { return false }
        return Self.base(from) == Self.base(call)
    }

    /// The end of a QSO: RR73, RRR or 73.
    public var isSignOff: Bool {
        guard let extra else { return false }
        return ["RR73", "RRR", "73"].contains(extra.split(separator: " ").last.map(String.init) ?? "")
    }

    // MARK: Words

    /// "<K1ABC>" → "K1ABC"; "<...>" stays.
    static func bare(_ w: String) -> String {
        guard w.hasPrefix("<"), w.hasSuffix(">"), w != "<...>" else { return w }
        return String(w.dropFirst().dropLast())
    }

    /// "IK1ABC/P" → "IK1ABC", "EA8/DL1XYZ" → "DL1XYZ".
    public static func base(_ call: String) -> String {
        let parts = bare(call).split(separator: "/").map(String.init)
        return parts.max { $0.count < $1.count } ?? call
    }

    static func isGrid(_ w: String) -> Bool {
        let c = Array(w.utf8)
        guard c.count == 4, w != "RR73" else { return false }
        return (65...82).contains(c[0]) && (65...82).contains(c[1]) && (48...57).contains(c[2]) && (48...57).contains(c[3])
    }

    /// A callsign: letters and digits with at least one digit, or a hash.
    static func looksLikeCall(_ w: String) -> Bool {
        if w.hasPrefix("<") && w.hasSuffix(">") { return true }
        let b = Array(w.utf8)
        guard b.count >= 3, b.count <= 13 else { return false }
        var digits = 0, letters = 0
        for ch in b {
            if (48...57).contains(ch) { digits += 1 } else if (65...90).contains(ch) { letters += 1 } else if ch != 47 { return false }
        }
        return digits > 0 && letters > 0
    }

    /// CQ modifiers: letters only (DX, POTA, TEST…) or three digits.
    static func isModifier(_ w: String) -> Bool {
        let b = Array(w.utf8)
        guard (1...4).contains(b.count) else { return false }
        return b.allSatisfy { (65...90).contains($0) } || (b.count == 3 && b.allSatisfy { (48...57).contains($0) })
    }
}
