import Foundation

/// A colour that can be saved.
public struct SSTVColor: Codable, Equatable, Sendable {
    public var r, g, b, a: Double

    public static let white = SSTVColor(r: 1, g: 1, b: 1, a: 1)
    public static let black = SSTVColor(r: 0, g: 0, b: 0, a: 1)
    public static let yellow = SSTVColor(r: 1, g: 0.85, b: 0.1, a: 1)

    public init(r: Double, g: Double, b: Double, a: Double) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }
}

/// A layer over the background: a text or a picture (a thumbnail, the
/// replay of a received picture). Canvas pixels, origin top left.
public struct SSTVLayer: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, image }

    public var id = UUID()
    public var kind: Kind
    public var x: Double
    public var y: Double
    public var width: Double
    /// Pictures: their height (proportions kept); texts: worked out from
    /// the text, the font and the width.
    public var height: Double

    // Text
    public var text = ""
    public var fontName = "Helvetica-Bold"
    public var fontSize = 28.0
    public var color = SSTVColor.white
    /// 0 left, 1 centre, 2 right.
    public var alignment = 1

    // Text outline, picture border.
    public var outlineColor = SSTVColor.black
    public var outlineWidth = 2.0

    // Picture
    public var path = ""

    /// Put there by a macro (replaced by the next one, removed by "No
    /// macros"). Optional so older saved pictures still load.
    public var fromMacro: Bool?

    public init(id: UUID = UUID(), kind: Kind, x: Double, y: Double, width: Double, height: Double) {
        self.id = id
        self.kind = kind
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var rect: CGRect {
        get { CGRect(x: x, y: y, width: width, height: height) }
        set { x = newValue.minX; y = newValue.minY; width = newValue.width; height = newValue.height }
    }

    public static func text(_ s: String, at p: CGPoint, width: Double = 220) -> SSTVLayer {
        var l = SSTVLayer(kind: .text, x: p.x - width / 2, y: p.y - 18, width: width, height: 36)
        l.text = s
        return l
    }

    public static func image(_ url: URL, center: CGPoint, size: CGSize) -> SSTVLayer {
        var l = SSTVLayer(kind: .image, x: center.x - size.width / 2, y: center.y - size.height / 2,
                          width: size.width, height: size.height)
        l.path = url.path
        l.outlineColor = .white
        l.outlineWidth = 2
        return l
    }
}

/// The whole TX picture: background (covering the canvas, moved and
/// zoomed) and layers, bottom to top. Saved as JSON (the editor's state
/// between launches; the macros of the next step).
public struct SSTVCompositionData: Codable, Equatable, Sendable {
    public var backgroundPath: String?
    public var zoom = 1.0
    public var offsetX = 0.0
    public var offsetY = 0.0
    public var layers: [SSTVLayer] = []
    /// The macro last loaded (nil: No macros).
    public var macroName: String?

    public init() {}
}
