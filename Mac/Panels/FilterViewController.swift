import AppKit
import ShackCore
import X6100Kit

/// RX filter: the filter display (with the RF spectrum around the dial),
/// changed by dragging it, and a drop-down
/// menu of presets. Lives inside the radio panel (RadioPanelViewController
/// embeds it in its `filterContainer`).
///
/// XIB: FilterViewController.xib
///   - view:         Custom View, class FrameView (rounded frame, colours in
///                   the Attributes inspector, like the scopes)
///   - shapeView:    Custom View, class FilterShapeView
///   - presetButton: NSButton (the gear) → action showPresets(_:); the menu
///                   opens under it
///   - notchAutoCheckbox: NSButton, Type "Check" → action toggleNotchAuto(_:)
///   - notchWidthSlider:  NSSlider (Continuous; range set in code, 10…100 Hz)
///                   → action notchWidthChanged(_:)
///
/// The notch is switched on and off with the DNF button of the radio
/// panel; AUTO and the width show only while it is on, the width only
/// without AUTO. Its centre is set by dragging it in the filter display. Notch
/// controls need 1KO125 with 7E 02; like on the radio, the notch is not
/// used in AM/NFM, so its controls are disabled there.
///
/// The presets follow the mode group (SSB, data, CW, AM/NFM); the one that
/// matches the radio's filter is checked. Changing the filter needs 1KO125
/// (7E 01): with other firmware the filter is shown but cannot be changed.
///
/// A plain button with its own menu rather than a pull-down NSPopUpButton:
/// the pull-down did not show its face image nor the items' images.
final class FilterViewController: PanelViewController {
    @IBOutlet weak var shapeView: FilterShapeView?
    @IBOutlet weak var presetButton: NSButton?
    @IBOutlet weak var notchAutoCheckbox: NSButton?
    @IBOutlet weak var notchWidthSlider: NSSlider?

    private static let unsupportedTip = "Changing the filter needs 1KO125 firmware with the 7E 01 command."

    override func viewDidLoad() {
        super.viewDidLoad()
        shapeView?.onChange = { [weak self] edges in self?.setFilter(edges) }
        shapeView?.onNotchChange = { [weak self] center in
            guard let self, var n = self.radio.notch else { return }
            n.center = center
            self.radio.setNotch(n)
        }
        if let slider = notchWidthSlider {
            slider.minValue = Double(NotchState.widthRange.lowerBound)
            slider.maxValue = Double(NotchState.widthRange.upperBound)
            slider.isContinuous = true
        }
        if let button = presetButton, button.image == nil {
            button.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Filter presets")
            button.imagePosition = .imageOnly
        }
        update()
        NotificationCenter.default.addObserver(forName: AppModel.appKindChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    // MARK: Actions

    /// Opens the preset menu under the button.
    @IBAction func showPresets(_ sender: NSButton) {
        guard let mode = radio.mode, radio.canSetFilter else { return }
        let group = FilterGroup(mode)
        let widest = group.presets.map(\.width).max() ?? 1
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (i, preset) in group.presets.enumerated() {
            let item = NSMenuItem(title: preset.title, action: #selector(presetChosen(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            let checked = radio.filterEdges.map { preset.matches($0, in: group) } ?? false
            item.state = checked ? .on : .off
            // Drawn by a view of our own: AppKit did not show the items'
            // images in this menu.
            item.view = PresetMenuItemView(title: preset.title, fraction: CGFloat(preset.width) / CGFloat(widest),
                                           checked: checked)
            menu.addItem(item)
        }
        // Just under the button, whichever way its coordinates run.
        let below = sender.isFlipped ? sender.bounds.maxY + 4 : sender.bounds.minY - 4
        menu.popUp(positioning: nil, at: NSPoint(x: sender.bounds.minX, y: below), in: sender)
    }

    @IBAction func toggleNotchAuto(_ sender: NSButton) {
        guard var n = radio.notch else { return update() }
        n.isAuto = sender.state == .on
        radio.setNotch(n)
    }

    @IBAction func notchWidthChanged(_ sender: NSSlider) {
        guard var n = radio.notch else { return }
        n.width = NotchState.snapWidth(Int(sender.doubleValue.rounded()))
        sender.doubleValue = Double(n.width)   // moves in the radio's 5 Hz steps
        radio.setNotch(n)
    }

    @objc private func presetChosen(_ item: NSMenuItem) {
        guard let mode = radio.mode else { return }
        let group = FilterGroup(mode)
        guard group.presets.indices.contains(item.tag) else { return }
        setFilter(group.presets[item.tag].edges(in: group, cwPitch: radio.cwPitch))
    }

    /// A filter set by hand: the user's from now on (PHONE stops setting
    /// its own, see RadioSettingsSession.userSetFilter).
    private func setFilter(_ edges: FilterEdges) {
        model.session.userSetFilter()
        radio.setFilterEdges(edges)
    }

    // MARK: Display

    private func update() {
        let connected = radio.state.isConnected
        let mode = connected ? radio.mode : nil
        let edges = connected ? radio.filterEdges : nil
        // A digital app sets its own filter: shown, not changeable.
        let editable = radio.canSetFilter && edges != nil && !model.isDigitalApp

        shapeView?.mode = mode
        shapeView?.dial = connected ? radio.frequency : nil
        shapeView?.cwPitch = radio.cwPitch
        shapeView?.edges = edges
        shapeView?.isEditable = editable

        presetButton?.isEnabled = editable

        // Notch.
        let notch = connected ? radio.notch : nil
        let notchUsable = radio.canSetNotch && mode != .am && mode != .nfm && !model.isDigitalApp
        shapeView?.notch = notch
        shapeView?.isNotchEditable = notchUsable && (notch?.isShown(in: mode) ?? false)
        let notchOn = notch?.isOn == true
        notchAutoCheckbox?.state = notch?.isAuto == true ? .on : .off
        if let n = notch { notchWidthSlider?.doubleValue = Double(n.width) }
        notchAutoCheckbox?.isHidden = !notchOn
        notchWidthSlider?.isHidden = !notchOn || notch?.isAuto == true
        notchWidthSlider?.toolTip = notch.map { "Notch width: \($0.width) Hz" }
        for control in [notchAutoCheckbox, notchWidthSlider] as [NSControl?] {
            control?.isEnabled = notchUsable
        }
        let tip = connected && radio.supportsFilterEdges == false ? Self.unsupportedTip : nil
        shapeView?.toolTip = tip
        presetButton?.toolTip = tip ?? "Filter presets"
    }

    // MARK: RadioObserver

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected { shapeView?.clearSpectrum() }
        update()
    }
    override func radioDidUpdateFrequency(_ radio: Radio) { shapeView?.dial = radio.frequency }
    override func radio(_ radio: Radio, didReceive scope: ScopeFrame) { shapeView?.showSpectrum(scope) }
    override func radioDidUpdateMode(_ radio: Radio) { update() }
    override func radioDidUpdateFilter(_ radio: Radio) { update() }
    override func radioDidUpdateControls(_ radio: Radio) { update() }
}

/// One preset in the menu: check mark, a small trapezoid as wide as the
/// preset (relative to the widest of the mode) and the title. Highlights
/// like a normal menu item and chooses it on mouse-up.
private final class PresetMenuItemView: NSView {
    private let title: String
    private let fraction: CGFloat
    private let checked: Bool
    private var hovered = false { didSet { needsDisplay = true } }

    init(title: String, fraction: CGFloat, checked: Bool) {
        self.title = title
        self.fraction = min(max(fraction, 0.15), 1)
        self.checked = checked
        super.init(frame: NSRect(x: 0, y: 0, width: 110, height: 22))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = hovered
        if highlighted {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 4, yRadius: 4).fill()
        }
        let color: NSColor = highlighted ? .selectedMenuItemTextColor : .labelColor

        if checked {
            let mark = "✓" as NSString
            mark.draw(at: NSPoint(x: 10, y: 3), withAttributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: color])
        }

        // Trapezoid, 30 points for the widest preset.
        let box = NSRect(x: 26, y: 5, width: 30, height: 12)
        let w = max(5, box.width * fraction)
        let x0 = box.midX - w / 2, x1 = box.midX + w / 2
        let skirt = min(3, w / 4)
        let shape = NSBezierPath()
        shape.move(to: NSPoint(x: x0, y: box.minY))
        shape.line(to: NSPoint(x: x0 + skirt, y: box.maxY))
        shape.line(to: NSPoint(x: x1 - skirt, y: box.maxY))
        shape.line(to: NSPoint(x: x1, y: box.minY))
        shape.close()
        color.withAlphaComponent(0.3).setFill()
        shape.fill()
        color.setStroke()
        shape.lineWidth = 1
        shape.stroke()

        (title as NSString).draw(at: NSPoint(x: 64, y: 3),
                                 withAttributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: color])
    }

    // Redraw when the pointer comes and goes, for the highlight.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func mouseUp(with event: NSEvent) {
        guard let item = enclosingMenuItem, let menu = item.menu else { return }
        menu.cancelTracking()
        if let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        }
    }
}
