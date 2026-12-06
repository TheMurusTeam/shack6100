import AppKit

/// A plain view with a background colour set in the XIB.
///
/// Set it as the class of a panel's main view (Identity inspector) and pick
/// the colour in the Attributes inspector (Fill Color). With no colour it
/// is transparent, like a normal NSView.
///
/// The colour is the backing layer's background rather than something
/// drawn in draw(_:): it never paints outside the view and does not
/// interfere with controls that render on their own layers.
final class BackgroundView: NSView {
    @IBInspectable var fillColor: NSColor? { didSet { needsDisplay = true } }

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
        // Resolved here so system colours follow light/dark mode.
        layer?.backgroundColor = fillColor?.cgColor
    }
}
