import UIKit
import ShackCore
import X6100Kit

/// Popover: the RX filter and the notch. On top the filter display, large
/// and for the finger: drag the edges (in SSB and data the whole passband
/// too, from inside it) and the notch (it moves; its width is the slider).
/// Under it the presets of the mode group (SSB, data, CW, AM/NFM), the
/// sliders (low and high edges for SSB and data, the width for CW and
/// AM/NFM), and the notch: on/off, AUTO, width, centre.
/// Changing the filter needs 1KO125 (7E 01), the notch 7E 02; a digital
/// app's filter is shown but not changeable; the notch is not used in
/// AM/NFM, as on the radio.
///
/// XIB: FilterViewController.xib (File's Owner: FilterViewController)
///   - shapeView:     View, class FilterShapeView (takesTouches on)
///   - summaryLabel:  UILabel ("SSB  300–2700 Hz  (2.4k)")
///   - presetsStack:  UIStackView, horizontal: the preset buttons are added in code
///   - lowRow, highRow, widthRow: UIStackView, each a label, a slider and a value
///   - lowSlider / highSlider / widthSlider → lowChanged: / highChanged: / widthChanged:
///   - lowValue / highValue / widthValue:  UILabel
///   - notchSwitch → notchSwitched:, notchAutoSwitch → notchAutoSwitched:
///   - notchWidthSlider → notchWidthChanged:, notchCenterSlider → notchCenterChanged:
///   - notchWidthValue, notchCenterValue: UILabel
///   - noteLabel:     UILabel (why something cannot be changed)
@MainActor
final class FilterViewController: UIViewController, RadioObserver {
    @IBOutlet private var shapeView: FilterShapeView!
    @IBOutlet private var summaryLabel: UILabel!
    @IBOutlet private var presetsStack: UIStackView!
    @IBOutlet private var lowRow: UIStackView!
    @IBOutlet private var highRow: UIStackView!
    @IBOutlet private var widthRow: UIStackView!
    @IBOutlet private var lowSlider: UISlider!
    @IBOutlet private var highSlider: UISlider!
    @IBOutlet private var widthSlider: UISlider!
    @IBOutlet private var lowValue: UILabel!
    @IBOutlet private var highValue: UILabel!
    @IBOutlet private var widthValue: UILabel!
    @IBOutlet private var notchSwitch: UISwitch!
    @IBOutlet private var notchAutoSwitch: UISwitch!
    @IBOutlet private var notchWidthSlider: UISlider!
    @IBOutlet private var notchCenterSlider: UISlider!
    @IBOutlet private var notchWidthValue: UILabel!
    @IBOutlet private var notchCenterValue: UILabel!
    @IBOutlet private var noteLabel: UILabel!

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }
    /// The group the presets were made for.
    private var shownGroup: FilterGroup?

    static func present(from source: UIView, in host: UIViewController) {
        let vc = FilterViewController(nibName: "FilterViewController", bundle: nil)
        host.presentPopover(vc, from: source)
        // Large: wherever it fits best.
        vc.popoverPresentationController?.permittedArrowDirections = .any
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        for label in [lowValue, highValue, widthValue, summaryLabel, notchWidthValue, notchCenterValue] {
            label?.font = .monospacedDigitSystemFont(ofSize: label?.font.pointSize ?? 17, weight: .regular)
        }
        shapeView.takesTouches = true
        shapeView.labelFontSize = 13
        shapeView.scaleFontSize = 11
        shapeView.onChange = { [weak self] edges in self?.set(edges) }
        shapeView.onNotchChange = { [weak self] center in
            guard let self, var n = self.radio.notch else { return }
            n.center = center
            self.radio.setNotch(n)
            self.notchCenterValue.text = "\(center) Hz"
            self.notchCenterSlider.value = Float(center)
        }
        notchWidthSlider.minimumValue = Float(NotchState.widthRange.lowerBound)
        notchWidthSlider.maximumValue = Float(NotchState.widthRange.upperBound)
        notchCenterSlider.minimumValue = Float(NotchState.centerRange.lowerBound)
        notchCenterSlider.maximumValue = Float(NotchState.centerRange.upperBound)
        radio.addObserver(self)
        if let frame = radio.lastScope { shapeView.showSpectrum(frame) }
        update()
        fitPreferredContentSize()
    }

    private var group: FilterGroup? { radio.mode.map(FilterGroup.init) }

    private var editable: Bool {
        radio.canSetFilter && radio.filterEdges != nil && !model.isDigitalApp
    }

    private var notchUsable: Bool {
        let mode = radio.state.isConnected ? radio.mode : nil
        return radio.canSetNotch && mode != .am && mode != .nfm && !model.isDigitalApp
    }

    // MARK: Filter actions

    private func snap(_ v: Float, _ group: FilterGroup) -> Int {
        Int((Double(v) / Double(group.step)).rounded()) * group.step
    }

    @IBAction func lowChanged(_ sender: UISlider) {
        guard let group, let e = radio.filterEdges else { return }
        set(group.clamp(low: snap(sender.value, group), high: e.high))
    }

    @IBAction func highChanged(_ sender: UISlider) {
        guard let group, let e = radio.filterEdges else { return }
        set(group.clamp(low: e.low, high: snap(sender.value, group), keepingLow: true))
    }

    @IBAction func widthChanged(_ sender: UISlider) {
        guard let group else { return }
        set(group.edges(width: snap(sender.value, group), cwPitch: radio.cwPitch))
    }

    private func set(_ edges: FilterEdges) {
        guard editable, edges != radio.filterEdges else { return }
        // By hand: the user's from now on (RadioSettingsSession.userSetFilter).
        model.session.userSetFilter()
        radio.setFilterEdges(edges)
    }

    // MARK: Notch actions

    @IBAction func notchSwitched(_ sender: UISwitch) {
        guard var n = radio.notch else { return update() }
        n.isOn = sender.isOn
        radio.setNotch(n)
    }

    @IBAction func notchAutoSwitched(_ sender: UISwitch) {
        guard var n = radio.notch else { return update() }
        n.isAuto = sender.isOn
        radio.setNotch(n)
    }

    @IBAction func notchWidthChanged(_ sender: UISlider) {
        guard var n = radio.notch else { return }
        n.width = NotchState.snapWidth(Int(sender.value.rounded()))
        notchWidthValue.text = "\(n.width) Hz"
        if n != radio.notch { radio.setNotch(n) }
    }

    @IBAction func notchCenterChanged(_ sender: UISlider) {
        guard var n = radio.notch else { return }
        n.center = NotchState.snapCenter(Int(sender.value.rounded()))
        notchCenterValue.text = "\(n.center) Hz"
        if n != radio.notch { radio.setNotch(n) }
    }

    // MARK: Display

    private func update() {
        let connected = radio.state.isConnected
        let group = self.group
        let edges = connected ? radio.filterEdges : nil
        let editable = self.editable

        shapeView.mode = connected ? radio.mode : nil
        shapeView.dial = connected ? radio.frequency : nil
        shapeView.cwPitch = radio.cwPitch
        shapeView.edges = edges
        shapeView.isEditable = editable

        if let group, let edges {
            let name: String
            switch group {
            case .ssb: name = "SSB"
            case .data: name = "DATA"
            case .cw: name = "CW"
            case .am: name = "AM / NFM"
            }
            summaryLabel.text = "\(name)   \(edges.low)–\(edges.high) Hz   (\(FilterPreset(width: edges.width).title))"
        } else {
            summaryLabel.text = "Filter not known yet"
        }

        if group != shownGroup { makePresets(group) }
        for case let button as UIButton in presetsStack.arrangedSubviews {
            guard let group, group.presets.indices.contains(button.tag) else { continue }
            let on = edges.map { group.presets[button.tag].matches($0, in: group) } ?? false
            var c: UIButton.Configuration = on ? .filled() : .gray()
            c.title = group.presets[button.tag].title
            button.configuration = c
            button.isEnabled = editable
        }

        let twoEdges = group?.hasTwoEdges ?? true
        lowRow.isHidden = !twoEdges
        highRow.isHidden = !twoEdges
        widthRow.isHidden = twoEdges
        if let group {
            let top = Float(6000)
            let minWidth = Float(group.widthRange.lowerBound)
            lowSlider.minimumValue = 0
            lowSlider.maximumValue = top - minWidth
            highSlider.minimumValue = minWidth
            highSlider.maximumValue = top
            widthSlider.minimumValue = Float(group.widthRange.lowerBound)
            widthSlider.maximumValue = Float(group.widthRange.upperBound)
        }
        if let edges {
            // Not while the finger is on it: the radio's answers would pull it back.
            if !lowSlider.isTracking { lowSlider.value = Float(edges.low) }
            if !highSlider.isTracking { highSlider.value = Float(edges.high) }
            if !widthSlider.isTracking { widthSlider.value = Float(edges.width) }
            lowValue.text = "\(edges.low) Hz"
            highValue.text = "\(edges.high) Hz"
            widthValue.text = "\(edges.width) Hz"
        }
        for slider in [lowSlider, highSlider, widthSlider] { slider?.isEnabled = editable }

        // Notch.
        let notch = connected ? radio.notch : nil
        let usable = notchUsable
        let on = notch?.isOn == true, auto = notch?.isAuto == true
        shapeView.notch = notch
        shapeView.isNotchEditable = usable && (notch?.isShown(in: radio.mode) ?? false)
        notchSwitch.isOn = on
        notchAutoSwitch.isOn = auto
        notchSwitch.isEnabled = usable
        notchAutoSwitch.isEnabled = usable && on
        notchWidthSlider.isEnabled = usable && on && !auto
        notchCenterSlider.isEnabled = usable && on && !auto
        if let n = notch {
            if !notchWidthSlider.isTracking { notchWidthSlider.value = Float(n.width) }
            if !notchCenterSlider.isTracking { notchCenterSlider.value = Float(n.center) }
            notchWidthValue.text = "\(n.width) Hz"
            notchCenterValue.text = "\(n.center) Hz"
        } else {
            notchWidthValue.text = "–"
            notchCenterValue.text = "–"
        }

        var notes: [String] = []
        if !connected {
            notes.append("Not connected")
        } else {
            if radio.supportsFilterEdges == false || !radio.hasFirmwareExtensions {
                notes.append("Changing the filter and the notch needs the 1KO125 firmware")
            }
            if model.isDigitalApp { notes.append("The open app sets its own filter and holds the notch") }
            if radio.mode == .am || radio.mode == .nfm { notes.append("The notch is not used in AM and NFM") }
        }
        noteLabel.text = notes.isEmpty ? nil : notes.joined(separator: "\n")
        noteLabel.isHidden = notes.isEmpty
    }

    private func makePresets(_ group: FilterGroup?) {
        shownGroup = group
        presetsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let group else { return }
        for (i, preset) in group.presets.enumerated() {
            let button = UIButton(configuration: .gray(), primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.set(preset.edges(in: group, cwPitch: self.radio.cwPitch))
            })
            button.tag = i
            button.configuration?.title = preset.title
            button.widthAnchor.constraint(equalToConstant: 80).isActive = true
            presetsStack.addArrangedSubview(button)
        }
    }

    // MARK: RadioObserver

    func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected { shapeView.clearSpectrum() }
        update()
    }
    func radioDidUpdateFrequency(_ radio: Radio) { shapeView.dial = radio.frequency }
    func radio(_ radio: Radio, didReceive scope: ScopeFrame) { shapeView.showSpectrum(scope) }
    func radioDidUpdateMode(_ radio: Radio) { update() }
    func radioDidUpdateFilter(_ radio: Radio) { update() }
    func radioDidUpdateControls(_ radio: Radio) { update() }
    func radioDidCheckFirmware(_ radio: Radio) { update() }
}
