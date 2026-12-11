import Foundation
import X6100Kit

/// An SSTV macro: a complete template of the TX picture's texts (position,
/// font, colours), and optionally its background. Texts may hold
/// placeholders, filled in when the picture is drawn (SSTVPlaceholders).
public struct SSTVMacro: Codable, Equatable, Sendable {
    public var name: String
    /// The texts (and any other layer saved with it).
    public var layers: [SSTVLayer]
    /// The background picture, when saved with it.
    public var backgroundPath: String?

    public init(name: String, layers: [SSTVLayer], backgroundPath: String? = nil) {
        self.name = name
        self.layers = layers
        self.backgroundPath = backgroundPath
    }
}

/// The macros, in one property list: ~/Library/Application Support/X6100/
/// SSTVMacros.plist. The first time: the radio's (tx_text/*.sstvtxt), laid
/// out as the radio lays them out: the other station's call top left, the
/// middle text centred, the bottom text with your call bottom right.
public enum SSTVMacros {
    public static var file: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("X6100/SSTVMacros.plist")
    }

    public static func load() -> [SSTVMacro] {
        let d = UserDefaults.standard
        guard let url = file, let data = try? Data(contentsOf: url),
              var list = try? PropertyListDecoder().decode([SSTVMacro].self, from: data) else {
            d.set(true, forKey: cqcqOffered)
            return radio
        }
        // CQCQ came after the radio's: added once to a list made before it
        // (deleted, it stays deleted).
        if !d.bool(forKey: cqcqOffered) {
            d.set(true, forKey: cqcqOffered)
            if !list.contains(where: { $0.name == cqcq.name }) {
                list.insert(cqcq, at: 0)
                save(list)
            }
        }
        return list
    }

    private static let cqcqOffered = "SSTVMacroCQCQOffered"

    public static func save(_ list: [SSTVMacro]) {
        guard let url = file else { return }
        let enc = PropertyListEncoder()
        enc.outputFormat = .xml
        guard let data = try? enc.encode(list) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// The radio's six macros (name, middle text, bottom text).
    public static let radioTexts: [(String, String, String)] = [
        ("CQ REPLY", "", "DE "),
        ("R595", "UR 595", "DE "),
        ("R575QSB", "UR 575 QSB", "DE "),
        ("R454QRM", "UR 454 QRM", "DE "),
        ("PSEQSL", "PSE QSL TNX", "DE "),
        ("73", "THANKS FOR QSO", "73 DE "),
    ]

    /// A CQ: "CQ CQ SSTV" at the top, your call at the bottom.
    public static var cqcq: SSTVMacro {
        var top = SSTVLayer(kind: .text, x: 10, y: 8, width: 300, height: 48)
        top.text = "CQ CQ SSTV"
        top.fontSize = 40
        top.color = .yellow
        top.fromMacro = true
        // Low enough to stay whole on 320 × 240 (the text is about 53 high).
        var b = SSTVLayer(kind: .text, x: 10, y: 182, width: 300, height: 53)
        b.text = "{MYCALL}"
        b.fontSize = 44
        b.fromMacro = true
        return SSTVMacro(name: "CQCQ", layers: [top, b], backgroundPath: nil)
    }

    /// CQCQ, then the radio's six; on a 320 × 256 canvas (the texts keep
    /// their place on 320 × 240).
    public static var radio: [SSTVMacro] {
        [cqcq] + radioMacros
    }

    private static var radioMacros: [SSTVMacro] {
        radioTexts.map { name, middle, bottom in
            var layers: [SSTVLayer] = []
            var top = SSTVLayer(kind: .text, x: 6, y: 5, width: 300, height: 43)
            top.text = "{CALL}"
            top.alignment = 0
            top.fontSize = 36
            top.color = .yellow
            layers.append(top)
            if !middle.isEmpty {
                var m = SSTVLayer(kind: .text, x: 10, y: 100, width: 300, height: 43)
                m.text = middle
                m.fontSize = 36
                layers.append(m)
            }
            // Low enough to stay whole on 320 × 240 (the text is about 39 high).
            var b = SSTVLayer(kind: .text, x: 14, y: 196, width: 300, height: 39)
            b.text = bottom + "{MYCALL}"
            b.alignment = 2
            b.fontSize = 32
            layers.append(b)
            for i in layers.indices { layers[i].fromMacro = true }
            return SSTVMacro(name: name, layers: layers, backgroundPath: nil)
        }
    }
}

/// Placeholders in the TX texts, filled in when drawing and sending.
public struct SSTVPlaceholders: Sendable {
    public var myCall = ""
    public var myName = ""
    public var myQTH = ""
    public var myLocator = ""
    public var call = ""
    public var rst = ""
    public var mode = ""

    public init(myCall: String = "", myName: String = "", myQTH: String = "", myLocator: String = "",
                call: String = "", rst: String = "", mode: String = "") {
        self.myCall = myCall
        self.myName = myName
        self.myQTH = myQTH
        self.myLocator = myLocator
        self.call = call
        self.rst = rst
        self.mode = mode
    }

    public static let help = "{MYCALL} {MYNAME} {MYQTH} {MYLOC} {CALL} {RST} {MODE} {UTC} {DATE}"

    public func resolve(_ text: String) -> String {
        guard text.contains("{") else { return text }
        let now = Date()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm"
        let utc = f.string(from: now) + "Z"
        f.dateFormat = "dd MMM yyyy"
        let date = f.string(from: now).uppercased()
        var s = text
        for (key, value) in [("{MYCALL}", myCall), ("{MYNAME}", myName), ("{MYQTH}", myQTH), ("{MYLOC}", myLocator),
                             ("{CALL}", call), ("{RST}", rst), ("{MODE}", mode), ("{UTC}", utc), ("{DATE}", date)] {
            s = s.replacingOccurrences(of: key, with: value, options: .caseInsensitive)
        }
        return s
    }
}
