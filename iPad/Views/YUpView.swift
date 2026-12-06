import UIKit

// Views ported from the Mac that draw with y growing upwards, so that they
// keep the Mac's arithmetic: YUpView flips the context, and its `text`
// helper flips it back for the words.

/// A view that draws with the origin at the bottom left, as AppKit.
class YUpView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        contentMode = .redraw
    }

    final override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        drawYUp(ctx)
        ctx.restoreGState()
    }

    /// Subclasses draw here: y = 0 at the bottom.
    func drawYUp(_ ctx: CGContext) {}

    /// Text with its bottom left at `p` (y up); `right`/`centered` align it.
    func text(_ s: String, at p: CGPoint, size: CGFloat, weight: UIFont.Weight = .regular,
              color: UIColor, right: Bool = false, centered: Bool = false) {
        text(s, at: p, font: .systemFont(ofSize: size, weight: weight), color: color, right: right, centered: centered)
    }

    func text(_ s: String, at p: CGPoint, font: UIFont, color: UIColor, right: Bool = false, centered: Bool = false) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let t = s as NSString
        let sz = t.size(withAttributes: a)
        let x = right ? p.x - sz.width : centered ? p.x - sz.width / 2 : p.x
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)      // back to UIKit's y down
        ctx.scaleBy(x: 1, y: -1)
        t.draw(at: CGPoint(x: x, y: bounds.height - p.y - sz.height), withAttributes: a)
        ctx.restoreGState()
    }

    func textWidth(_ s: String, size: CGFloat, weight: UIFont.Weight = .regular) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight)]).width
    }

    /// A small white cross: the station.
    func stationCross(at p: CGPoint) {
        let c = UIBezierPath()
        c.move(to: CGPoint(x: p.x - 4, y: p.y)); c.addLine(to: CGPoint(x: p.x + 4, y: p.y))
        c.move(to: CGPoint(x: p.x, y: p.y - 4)); c.addLine(to: CGPoint(x: p.x, y: p.y + 4))
        c.lineWidth = 1.5
        UIColor.white.setStroke()
        c.stroke()
    }
}
