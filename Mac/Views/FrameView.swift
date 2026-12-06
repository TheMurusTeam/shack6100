import AppKit

/// A container that puts its subviews inside one rounded frame, like the
/// frames of the AF scopes: the subviews are clipped to the rounded
/// corners and the border is drawn over them.
///
/// In the XIB: add a Custom View of this class, then move the views to
/// frame (e.g. spectrum and waterfall) inside it, leaving `padding` free
/// on each side if you want a gap between them and the border.
final class FrameView: NSView {
    @IBInspectable var frameColor: NSColor = NSColor(calibratedWhite: 0.63, alpha: 1) { didSet { needsDisplay = true } }
    @IBInspectable var frameWidth: CGFloat = 2 { didSet { needsDisplay = true } }
    @IBInspectable var cornerRadius: CGFloat = 6 { didSet { needsDisplay = true } }
    /// Inside the frame, behind the subviews (none = transparent).
    @IBInspectable var fillColor: NSColor? = .black { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        // Colours resolved here so system colours follow light/dark mode.
        layer.backgroundColor = fillColor?.cgColor
        layer.cornerRadius = cornerRadius
        layer.masksToBounds = true          // subviews follow the corners
        layer.borderWidth = frameWidth      // drawn above the subviews
        layer.borderColor = frameColor.cgColor
    }
}
