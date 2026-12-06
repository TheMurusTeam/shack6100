/// A text macro of the keyboard modes (RTTY now; later FT8 and the like).
/// Placeholders, replaced when the macro is put in the text to send:
///   <MYCALL> <MYLOC> <MYQTH> <MYNAME>  the station, read from the radio
///   <CALL>                             the other station (the DX field)
/// A placeholder with nothing to put in it stays as it is, and the text
/// cannot be sent until it is filled in by hand.
public struct KeyboardMacro: Equatable, Sendable {
    public var name: String
    public var text: String

    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }

    /// The built-in RTTY macros.
    public static let rttyDefaults: [KeyboardMacro] = [
        KeyboardMacro(name: "CQ", text: """
            CQ CQ CQ DE <MYCALL> <MYCALL> <MYCALL>
            CQ CQ CQ DE <MYCALL> <MYCALL> <MYCALL> PSE K
            """),
        KeyboardMacro(name: "Answer CQ", text: "<CALL> <CALL> DE <MYCALL> <MYCALL> <MYCALL> PSE K"),
        KeyboardMacro(name: "First over", text: """
            <CALL> DE <MYCALL>
            TNX FER CALL
            UR RST 599 599
            NAME <MYNAME> <MYNAME>
            QTH <MYQTH> <MYQTH>
            LOC <MYLOC> <MYLOC>
            HW? <CALL> DE <MYCALL> K
            """),
        KeyboardMacro(name: "Reply", text: """
            <CALL> DE <MYCALL>
            R R TNX FER RPRT
            UR RST 599 599
            NAME <MYNAME> <MYNAME>
            QTH <MYQTH> <MYQTH>
            LOC <MYLOC> <MYLOC>
            BTU <CALL> DE <MYCALL> K
            """),
        KeyboardMacro(name: "BTU", text: "BTU <CALL> DE <MYCALL> K"),
        KeyboardMacro(name: "73", text: """
            <CALL> DE <MYCALL>
            TNX FER QSO ES 73 GL
            <CALL> DE <MYCALL> SK
            """),
        KeyboardMacro(name: "QRZ?", text: "QRZ? DE <MYCALL> K"),
        KeyboardMacro(name: "RYRYRY", text: "RYRYRYRYRYRYRYRYRYRYRYRYRYRYRYRY DE <MYCALL>"),
    ]

    /// `text` with the placeholders that have a value replaced.
    public static func expand(_ text: String, station: StationInfo?, dxCall: String) -> String {
        var values: [String: String] = ["<CALL>": dxCall.trimmingSpaces.uppercased()]
        if let station {
            values["<MYCALL>"] = station.callsign
            values["<MYLOC>"] = station.locator
            values["<MYQTH>"] = station.qth
            values["<MYNAME>"] = station.name
        }
        var out = text
        for (key, value) in values where !value.isEmpty {
            out = out.replacing(key, with: value)
        }
        return out
    }

    /// Placeholders still in `text` (`<CALL>`, `<MYNAME>`…), in order.
    public static func placeholders(in text: String) -> [String] {
        var found: [String] = []
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "<") {
            let after = rest[rest.index(after: open)...]
            guard let close = after.firstIndex(of: ">") else { break }
            let name = after[..<close]
            if !name.isEmpty, name.allSatisfy({ $0.isUppercase || $0.isNumber }) {
                found.append("<\(name)>")
            }
            rest = after[after.index(after: close)...]
        }
        return found
    }

    /// Whether `word` looks like a callsign: letters and digits (and /),
    /// 3 to 12 characters, at least one letter and one digit.
    public static func looksLikeCallsign(_ word: String) -> Bool {
        let w = word.uppercased()
        guard (3...12).contains(w.count),
              w.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "/" }),
              w.contains(where: \.isNumber), w.contains(where: \.isLetter),
              !w.hasPrefix("/"), !w.hasSuffix("/") else { return false }
        return true
    }
}

extension String {
    var trimmingSpaces: String {
        var s = Substring(self)
        while s.first?.isWhitespace == true { s = s.dropFirst() }
        while s.last?.isWhitespace == true { s = s.dropLast() }
        return String(s)
    }
}
