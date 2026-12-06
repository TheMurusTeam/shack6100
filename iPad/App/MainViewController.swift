import UIKit
import ShackCore
import X6100Kit

/// The main screen once connected, as the Mac's main window:
///   - the radio panel at the top (RadioPanelViewController), the same in
///     every app, with the App menu;
///   - the scope (ScopeViewController);
///   - the app area under it, which changes with the app (PHONE: the
///     info tabs and the AF scopes, PhoneContextViewController; FT8: the
///     controls, messages and map, FTxContextViewController, whose audio
///     waterfall takes the scope's place and the area grows);
///   - the footer: the app's TX bar on the left (PHONE:
///     PhoneTXBarViewController); in WEFAX, NAVTEX and DSC the app panel's
///     buttons instead (WEFAXFooter.xib…, PanelFooterViewController); the
///     status line and Disconnect.
///
/// XIB: MainViewController.xib (File's Owner: MainViewController), plain
/// views the panels are put in: radioPanelContainer, scopeContainer,
/// appContainer, txBarContainer; statusLabel; Disconnect → disconnect:.
@MainActor
final class MainViewController: UIViewController, RadioObserver {
    @IBOutlet private var radioPanelContainer: UIView!
    @IBOutlet private var scopeContainer: UIView!
    @IBOutlet private var appContainer: UIView!
    @IBOutlet private var txBarContainer: UIView!
    @IBOutlet private var statusLabel: UILabel!

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    private let radioPanel = RadioPanelViewController(nibName: "RadioPanelViewController", bundle: nil)
    private let scope = ScopeViewController(nibName: "ScopeViewController", bundle: nil)
    private(set) var app: RadioApp = .voice
    /// The app's panels, swapped with the app.
    private var appPanel: UIViewController?
    private var txBar: UIViewController?
    /// What the app shows in the scope's place, if anything.
    private var scopeReplacement: UIViewController?
    /// The app area's height from the XIB (PHONE), and the scope's height
    /// used instead by the digital apps (the area takes the rest).
    private var appAreaHeight: NSLayoutConstraint?
    private var digitalScopeHeight: NSLayoutConstraint?
    static let digitalScopeHeight: CGFloat = 170
    /// The XIB's constraints for the full-width scope above the app area
    /// (the scope's sides, the app area's top), set aside while an app lays
    /// the scope over a view of its own (`AppPanel.scopeGuide`, DSC).
    private var fullWidthScope: [NSLayoutConstraint] = []
    private var narrowScope: [NSLayoutConstraint] = []

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        embed(radioPanel, in: radioPanelContainer)
        embed(scope, in: scopeContainer)
        appAreaHeight = appContainer.constraints.first { $0.firstAttribute == .height && $0.secondItem == nil }
        digitalScopeHeight = scopeContainer.heightAnchor.constraint(equalToConstant: Self.digitalScopeHeight)
        fullWidthScope = view.constraints.filter { c in
            func on(_ item: AnyObject?, _ attribute: NSLayoutConstraint.Attribute, _ v: UIView,
                    _ attributes: [NSLayoutConstraint.Attribute]) -> Bool {
                item === v && attributes.contains(attribute)
            }
            return on(c.firstItem, c.firstAttribute, scopeContainer, [.leading, .trailing, .left, .right])
                || on(c.secondItem, c.secondAttribute, scopeContainer, [.leading, .trailing, .left, .right])
                || on(c.firstItem, c.firstAttribute, appContainer, [.top])
                || on(c.secondItem, c.secondAttribute, appContainer, [.top])
        }
        radioPanel.onSelectApp = { [weak self] app in self?.show(app) }
        radio.addObserver(self)
        show(.voice)
        showFirmware()
    }

    // MARK: Apps

    /// The app's area and TX bar.
    func show(_ app: RadioApp) {
        closeApp()
        self.app = app
        radioPanel.app = app
        model.app = app
        model.isFixedFrequencyApp = app.isFixedFrequency
        model.isDigitalApp = app.isDigital
        // Digital modes use the station identity: read it again, it may
        // have been changed on the radio since connecting.
        if app.isDigital { radio.readStation() }
        switch app {
        case .ft8:
            let ftx = FTxContextViewController(nibName: "FTxContextViewController", bundle: nil)
            appPanel = ftx
            txBar = FTxTXBarViewController(panel: ftx)
        case .rtty:
            let rtty = RTTYContextViewController(nibName: "RTTYContextViewController", bundle: nil)
            appPanel = rtty
            txBar = RTTYTXBarViewController(panel: rtty)
        case .dsc:      // listening only: the panel's buttons in the footer
            let dsc = DSCContextViewController(nibName: "DSCContextViewController", bundle: nil)
            appPanel = dsc
            txBar = PanelFooterViewController(nibName: "DSCFooter", panel: dsc)
        case .navtex:
            let navtex = NAVTEXContextViewController(nibName: "NAVTEXContextViewController", bundle: nil)
            appPanel = navtex
            txBar = PanelFooterViewController(nibName: "NAVTEXFooter", panel: navtex)
        case .wefax:
            let wefax = WEFAXContextViewController(nibName: "WEFAXContextViewController", bundle: nil)
            appPanel = wefax
            txBar = PanelFooterViewController(nibName: "WEFAXFooter", panel: wefax)
        case .sstv:
            let sstv = SSTVContextViewController(nibName: "SSTVContextViewController", bundle: nil)
            appPanel = sstv
            txBar = SSTVTXBarViewController(panel: sstv)
        case .cw:
            appPanel = CWContextViewController(nibName: "CWContextViewController", bundle: nil)
            txBar = nil     // receive only
        default:        // PHONE
            appPanel = PhoneContextViewController(nibName: "PhoneContextViewController", bundle: nil)
            txBar = PhoneTXBarViewController(nibName: "PhoneTXBarViewController", bundle: nil)
        }
        if let appPanel { embed(appPanel, in: appContainer) }
        if let txBar { embed(txBar, in: txBarContainer) }
        layOut(digital: app.isDigital, scopeGuide: (appPanel as? AppPanel)?.scopeGuide)
        // The scope, or what the app shows in its place.
        if let replacement = (appPanel as? AppPanel)?.scopePanel {
            remove(scope)
            embed(replacement, in: scopeContainer)
            scopeReplacement = replacement
        } else if scope.parent == nil {
            embed(scope, in: scopeContainer)
        }
    }

    /// Closes the app shown (it gives the radio back): before another app,
    /// or when disconnecting.
    func closeApp() {
        (appPanel as? AppPanel)?.appWillClose()
        for vc in [appPanel, txBar, scopeReplacement].compactMap({ $0 }) { remove(vc) }
        appPanel = nil
        txBar = nil
        scopeReplacement = nil
    }

    /// PHONE: the app area as tall as in the XIB. Digital apps: the scope
    /// (their waterfall) lower, the app area taking the rest. An app with a
    /// scope guide (DSC): the app area from the radio panel down, the scope
    /// laid over the guide.
    private func layOut(digital: Bool, scopeGuide: UIView? = nil) {
        NSLayoutConstraint.deactivate(narrowScope)
        narrowScope = []
        appAreaHeight?.isActive = false
        digitalScopeHeight?.isActive = false
        if let guide = scopeGuide {
            NSLayoutConstraint.deactivate(fullWidthScope)
            narrowScope = [
                appContainer.topAnchor.constraint(equalTo: radioPanelContainer.bottomAnchor),
                scopeContainer.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
                scopeContainer.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
                scopeContainer.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            ]
            NSLayoutConstraint.activate(narrowScope)
            view.bringSubviewToFront(scopeContainer)
        } else {
            NSLayoutConstraint.activate(fullWidthScope)
            (digital ? digitalScopeHeight : appAreaHeight)?.isActive = true
        }
        view.layoutIfNeeded()
    }

    private func embed(_ child: UIViewController, in container: UIView) {
        // The containers at their real size first (in the XIB they are
        // 100 points wide): the child's constraints would not fit.
        view.layoutIfNeeded()
        addChild(child)
        child.view.frame = container.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(child.view)
        child.didMove(toParent: self)
    }

    private func remove(_ child: UIViewController) {
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
    }

    // MARK: Status

    private func showFirmware() {
        if radio.supportsBusy == false {
            setStatus("This firmware has no 1KO125 extensions: receive only, transmitting is off", color: .systemOrange)
        }
    }

    private func setStatus(_ text: String, color: UIColor = .secondaryLabel) {
        statusLabel.text = text
        statusLabel.textColor = color
    }

    @IBAction func disconnect(_ sender: Any) {
        model.disconnect()
    }

    // MARK: RadioObserver

    func radio(_ radio: Radio, transmitDidStop reason: String) {
        setStatus(reason, color: .systemOrange)
    }

    func radio(_ radio: Radio, audioDidFail message: String) {
        setStatus("Audio: \(message)", color: .systemRed)
    }

    func radioDidCheckFirmware(_ radio: Radio) { showFirmware() }

    func radioDidUpdateBusy(_ radio: Radio) {
        setStatus(radio.isBusy ? "An app is open on the radio: close it to use Shack 6100" : "")
    }
}

/// The footer of an app that does not transmit (WEFAX, NAVTEX, DSC): its
/// panel's buttons, from a XIB of their own whose File's Owner is the
/// panel (outlets and actions are the panel's). The XIB is read here, before
/// the panel's view loads, so the panel finds its buttons in viewDidLoad.
@MainActor
final class PanelFooterViewController: UIViewController {
    private let footerView: UIView

    init(nibName: String, panel: UIViewController) {
        footerView = UINib(nibName: nibName, bundle: nil).instantiate(withOwner: panel)
            .compactMap { $0 as? UIView }.first ?? UIView()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        view = footerView
        view.backgroundColor = .clear
    }
}
