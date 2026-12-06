import Foundation

/// Telling a callsign in received text (CW, RTTY, FT8, spots, fields), and
/// the base call a lookup (QRZ.COM) wants.
public enum Callsign {
    /// Prefix, digit, suffix: "IK1ABC", "9A2XY", "3DA0RU", "W1AW", "A61BK".
    private static let shape = try! NSRegularExpression(pattern: "^[A-Z0-9]{1,3}[0-9][A-Z0-9]{0,3}[A-Z]$")
    /// Words that look like a call but are not (FT8, CW and RTTY talk).
    private static let notCalls: Set<String> = ["CQ", "DE", "DX", "QRZ", "QRP", "TEST", "RR73", "RRR", "R73", "TU", "5NN", "599", "73", "88"]

    /// The base call of `word` if it is one: upper case, without
    /// punctuation around it, the portable part removed ("EA8/IK1ABC/P" →
    /// "IK1ABC"), its prefix known to the DXCC list; nil otherwise (a
    /// locator, a report, a Q code, "<...>").
    public static func base(_ word: String, dxcc: DXCC = .shared) -> String? {
        var w = word.uppercased().trimmingCharacters(in: CharacterSet.alphanumerics.union(["/"]).inverted)
        if w.hasPrefix("<"), w.hasSuffix(">") { w = String(w.dropFirst().dropLast()) }
        guard w.count >= 3, w.count <= 20, !w.contains("..."), !notCalls.contains(w) else { return nil }
        // The part that is a call: the longest that has the shape.
        let parts = w.split(separator: "/").map(String.init)
        guard let call = parts.filter(matchesShape).max(by: { $0.count < $1.count }) else { return nil }
        guard !isLocator(call), dxcc.lookup(call) != nil else { return nil }
        return call
    }

    /// The first call in a text (a selection, a line), nil if none.
    public static func first(in text: String, dxcc: DXCC = .shared) -> String? {
        for w in text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "," || $0 == ":" }) {
            if let c = base(String(w), dxcc: dxcc) { return c }
        }
        return nil
    }

    static func matchesShape(_ s: String) -> Bool {
        shape.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) != nil
            && s.contains(where: \.isLetter)
    }

    /// "JN45", "JN45AB": two letters A–R, two digits, two letters.
    static func isLocator(_ s: String) -> Bool {
        let c = Array(s)
        guard c.count == 4 || c.count == 6 else { return false }
        let field: (Character) -> Bool = { $0 >= "A" && $0 <= "R" }
        guard field(c[0]), field(c[1]), c[2].isNumber, c[3].isNumber else { return false }
        return c.count == 4 || (c[4].isLetter && c[5].isLetter)
    }

    /// The QRZ.COM page of a call.
    public static func qrzURL(_ call: String) -> URL? {
        URL(string: "https://www.qrz.com/db/" + (call.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? call))
    }
}
