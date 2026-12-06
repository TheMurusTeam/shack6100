import UIKit
import ShackCore
import X6100Kit

/// Popover: RF gain, squelch, TX power (0.1…10 W) and the scope zoom, as
/// the Mac's radio panel. Squelch and zoom are locked in the
/// fixed-frequency apps (FT8…), as on the Mac.
///
/// XIB: LevelsViewController.xib (File's Owner: LevelsViewController)
///   - rfGainSlider → rfGainChanged:, squelchSlider → squelchChanged:,
///     powerSlider → powerChanged:  (ranges set in code)
///   - rfGainValue, squelchValue, powerValue: UILabel
///   - zoomControl: UISegmentedControl (segments set in code) → zoomChanged:
@MainActor
final class LevelsViewController: UIViewController, RadioObserver {
    @IBOutlet private var rfGainSlider: UISlider!
    @IBOutlet private var squelchSlider: UISlider!
    @IBOutlet private var powerSlider: UISlider!
    @IBOutlet private var rfGainValue: UILabel!
    @IBOutlet private var squelchValue: UILabel!
    @IBOutlet private var powerValue: UILabel!
    @IBOutlet private var zoomControl: UISegmentedControl!

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    static func present(from source: UIView, in host: UIViewController) {
        host.presentPopover(LevelsViewController(nibName: "LevelsViewController", bundle: nil), from: source)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        for (slider, level) in [(rfGainSlider, RadioLevel.rfGain), (squelchSlider, .squelch), (powerSlider, .rfPower)] {
            slider?.minimumValue = Float(level.range.lowerBound)
            slider?.maximumValue = Float(level.range.upperBound)
        }
        zoomControl.removeAllSegments()
        for (i, z) in ScopeZoom.levels.enumerated() { zoomControl.insertSegment(withTitle: "×\(z)", at: i, animated: false) }
        for label in [rfGainValue, squelchValue, powerValue] {
            label?.font = .monospacedDigitSystemFont(ofSize: 17, weight: .regular)
        }
        radio.addObserver(self)
        update()
        fitPreferredContentSize()
    }

    // MARK: Actions

    @IBAction func rfGainChanged(_ sender: UISlider) {
        let p = Int(sender.value.rounded())
        rfGainValue.text = "\(p)%"
        radio.setLevel(.rfGain, percent: p)
    }

    @IBAction func squelchChanged(_ sender: UISlider) {
        let p = Int(sender.value.rounded())
        squelchValue.text = "\(p)%"
        radio.setLevel(.squelch, percent: p)
    }

    @IBAction func powerChanged(_ sender: UISlider) {
        let p = Int(sender.value.rounded())
        powerValue.text = Self.watts(p)
        radio.setLevel(.rfPower, percent: p)
    }

    @IBAction func zoomChanged(_ sender: UISegmentedControl) {
        guard ScopeZoom.levels.indices.contains(sender.selectedSegmentIndex) else { return }
        radio.setScopeZoom(ScopeZoom.levels[sender.selectedSegmentIndex])
    }

    private static func watts(_ percent: Int) -> String {
        String(format: "%.1f W", Double(percent) / 10)
    }

    // MARK: Display

    private func update() {
        let connected = radio.state.isConnected
        let tunable = connected && !model.isFixedFrequencyApp
        let levels = radio.levels
        if let v = levels[.rfGain] {
            if !rfGainSlider.isTracking { rfGainSlider.value = Float(v) }
            rfGainValue.text = "\(v)%"
        }
        if let v = levels[.squelch] {
            if !squelchSlider.isTracking { squelchSlider.value = Float(v) }
            squelchValue.text = "\(v)%"
        }
        if let v = levels[.rfPower] {
            if !powerSlider.isTracking { powerSlider.value = Float(v) }
            powerValue.text = Self.watts(v)
        }
        rfGainSlider.isEnabled = connected && levels[.rfGain] != nil
        squelchSlider.isEnabled = tunable && levels[.squelch] != nil
        powerSlider.isEnabled = connected && levels[.rfPower] != nil

        let zoom = radio.scopeZoom ?? radio.lastScope.flatMap { ScopeZoom.zoom(of: $0) }
        zoomControl.selectedSegmentIndex = zoom.flatMap { ScopeZoom.levels.firstIndex(of: $0) } ?? UISegmentedControl.noSegment
        zoomControl.isEnabled = tunable
    }

    // MARK: RadioObserver

    func radio(_ radio: Radio, didChangeState state: TransportState) { update() }
    func radioDidUpdateControls(_ radio: Radio) { update() }
}
