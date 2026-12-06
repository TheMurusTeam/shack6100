import UIKit

/// A rounded frame like the AF scopes' (the Mac's FrameView): a border
/// around whatever lies on it. Colours and sizes in the XIB.
final class FrameView: UIView {
    @IBInspectable var frameColor: UIColor = UIColor(white: 0.63, alpha: 1) { didSet { applyStyle() } }
    @IBInspectable var frameWidth: CGFloat = 2 { didSet { applyStyle() } }
    @IBInspectable var cornerRadius: CGFloat = 6 { didSet { applyStyle() } }
    @IBInspectable var fillColor: UIColor = .black { didSet { applyStyle() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        applyStyle()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        applyStyle()
    }

    private func applyStyle() {
        backgroundColor = fillColor
        layer.borderColor = frameColor.cgColor
        layer.borderWidth = frameWidth
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
    }
}
