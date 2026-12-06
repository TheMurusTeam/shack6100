import AppKit
import ShackCore
import X6100Kit

/// Base class of the panels. Each panel has a XIB with the same name as
/// its class (e.g. RadioPanelViewController.xib), whose File's Owner is
/// the controller and whose `view` outlet is connected.
///
/// While a panel's XIB does not exist yet the panel shows a grey
/// placeholder with its name, so XIBs can be created one at a time.
@MainActor
class PanelViewController: NSViewController, RadioObserver {
    var model: AppModel { .shared }
    var radio: Radio { AppModel.shared.radio }

    init() {
        let name = String(describing: type(of: self))
        let hasNib = Bundle.main.path(forResource: name, ofType: "nib") != nil
        super.init(nibName: hasNib ? name : nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Panels are created in code and load their own XIB")
    }

    override func loadView() {
        if nibName != nil {
            super.loadView()
        } else {
            view = PlaceholderView(title: "\(type(of: self)).xib")
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        radio.addObserver(self)
    }

    /// True when the XIB was found (outlets can be used).
    var hasInterface: Bool { nibName != nil }

    /// A context panel that shows something else in the scope's place
    /// (FT8's audio waterfall) returns it here.
    var scopePanel: PanelViewController? { nil }

    /// Narrow scope: a view of the panel whose top and bottom the scope
    /// follows (SSTV: the browser beside it); nil: the default height.
    var scopeGuide: NSView? { nil }

    /// Narrow scope: a view of the panel whose left edge and width the
    /// scope follows (SSTV: the TX canvas under it); nil: the default width.
    var scopeColumnGuide: NSView? { nil }

    /// The panel is about to be removed (another app chosen, or the main
    /// window closing): stop timers, give back what it took on the radio.
    func panelWillClose() {}

    // MARK: RadioObserver
    // Declared here so that subclasses can override them: protocol
    // extension defaults alone would never dispatch to a subclass.

    func radio(_ radio: Radio, didChangeState state: TransportState) {}
    func radioDidUpdateFrequency(_ radio: Radio) {}
    func radioDidUpdateMode(_ radio: Radio) {}
    func radioDidUpdateFilter(_ radio: Radio) {}
    func radioDidUpdateMeter(_ radio: Radio) {}
    func radioDidUpdateControls(_ radio: Radio) {}
    func radio(_ radio: Radio, didReceive scope: ScopeFrame) {}
    func radio(_ radio: Radio, audioDidFail message: String) {}
    func radioDidUpdateTransmit(_ radio: Radio) {}
    func radio(_ radio: Radio, transmitDidStop reason: String) {}
    func radio(_ radio: Radio, micLevel: Float) {}
    func radioDidUpdateStation(_ radio: Radio) {}
    func radioDidUpdateTXMeter(_ radio: Radio) {}
}

/// Grey box with a label, shown in place of a missing XIB.
final class PlaceholderView: NSView {
    private let title: String

    init(title: String) {
        self.title = title
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.5, alpha: 0.15).setFill()
        bounds.fill()
        NSColor(calibratedWhite: 0.5, alpha: 0.5).setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let text = title as NSString
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                  withAttributes: attributes)
    }
}
