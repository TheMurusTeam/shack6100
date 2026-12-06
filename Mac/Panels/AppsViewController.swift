import AppKit
import ShackCore
import X6100Kit

/// Top panel: chooses the app.
///
/// XIB: AppsViewController.xib
///   - appSelector: NSSegmentedControl (selection: Select One). Its
///     segments are filled from RadioApp in code, plus CHANNELS at the end
///     (not an app: it opens the channels sheet; enabled in PHONE, CW
///     and RTTY only; in CW and RTTY a channel sets the frequency only); style it as you like. Action → appChanged(_:)
final class AppsViewController: PanelViewController {
    @IBOutlet weak var appSelector: NSSegmentedControl?

    /// Called when the user picks another app.
    var onSelect: ((RadioApp) -> Void)?

    private(set) var selectedApp: RadioApp = .voice

    /// The CHANNELS segment, after the apps.
    private static let channelsSegment = RadioApp.allCases.count

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let appSelector else { return }
        let n = RadioApp.allCases.count + 1
        appSelector.segmentCount = n
        for app in RadioApp.allCases {
            appSelector.setLabel(app.title, forSegment: app.rawValue)
            appSelector.setEnabled(app.isAvailable, forSegment: app.rawValue)
        }
        appSelector.setLabel("CHANNELS", forSegment: Self.channelsSegment)
        sizeSegments()
        appSelector.selectedSegment = selectedApp.rawValue
        syncChannels()
    }

    /// The window was resized: the control follows (XIB), the segments
    /// share its width again.
    override func viewDidLayout() {
        super.viewDidLayout()
        sizeSegments()
    }

    /// Equal segments across the control's width.
    private var sizedForWidth: CGFloat = 0
    func sizeSegments() {
        guard let appSelector, appSelector.bounds.width != sizedForWidth else { return }
        sizedForWidth = appSelector.bounds.width
        let n = appSelector.segmentCount
        let w = floor((appSelector.bounds.width - CGFloat(n) * 2) / CGFloat(n))
        for i in 0..<n { appSelector.setWidth(w, forSegment: i) }
    }

    /// Selects an app from code (no `onSelect`).
    func select(_ app: RadioApp) {
        selectedApp = app
        appSelector?.selectedSegment = app.rawValue
        syncChannels()
    }

    /// CHANNELS: PHONE, CW and RTTY, connected.
    private var channelsAvailable: Bool {
        radio.state.isConnected && (selectedApp == .voice || selectedApp == .cw || selectedApp == .rtty)
    }

    private func syncChannels() {
        appSelector?.setEnabled(channelsAvailable, forSegment: Self.channelsSegment)
    }

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        syncChannels()
    }

    @IBAction func appChanged(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == Self.channelsSegment {
            sender.selectedSegment = selectedApp.rawValue
            guard channelsAvailable, let w = view.window else { return }
            ChannelsSheetController.show(over: w, radio: radio, frequencyOnly: selectedApp != .voice)
            return
        }
        guard let app = RadioApp(rawValue: sender.selectedSegment), app.isAvailable else {
            sender.selectedSegment = selectedApp.rawValue
            return
        }
        selectedApp = app
        syncChannels()
        onSelect?(app)
    }
}
