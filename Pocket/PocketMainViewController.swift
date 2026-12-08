import UIKit
import ShackCore
import X6100Kit

/// The iPhone's main screen once connected, PHONE for now. Top to bottom:
///   - the app button (PHONE, FT8…: a sheet to choose, PocketModesViewController)
///     and Disconnect;
///   - the radio panel: the iPad's RadioPanelViewController with the
///     iPhone's XIB (PocketRadioPanel.xib);
///   - the quick DSP buttons ATT, PRE, NB, NR, AINR: the iPad's
///     DSPViewController with a XIB of its own (PocketDSPBar.xib);
///   - the scope (the iPad's ScopeViewController and XIB), taking the
///     height left;
///   - PHONE's TX bar: the iPad's PhoneTXBarViewController with the
///     iPhone's XIB (PocketPhoneTXBar.xib).
/// Only containers, laid out in code; the panels are the iPad's.
@MainActor
final class PocketMainViewController: UIViewController {
    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    private let radioPanel = RadioPanelViewController(nibName: "PocketRadioPanel", bundle: nil)
    private let dspBar = DSPViewController(nibName: "PocketDSPBar", bundle: nil)
    private let scope = ScopeViewController(nibName: "ScopeViewController", bundle: nil)
    private let txBar = PhoneTXBarViewController(nibName: "PocketPhoneTXBar", bundle: nil)

    /// The app shown; its button opens the sheet of the apps.
    private(set) var app: RadioApp = .voice
    private let appButton = UIButton(type: .system)

    /// The XIBs' heights.
    private static let radioPanelHeight: CGFloat = 346
    private static let dspBarHeight: CGFloat = 44
    private static let txBarHeight: CGFloat = 64

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        // As the iPad's App button: filled, purple.
        var c = UIButton.Configuration.filled()
        c.baseBackgroundColor = .systemPurple
        c.cornerStyle = .medium
        c.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
        c.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
        c.imagePlacement = .trailing
        c.imagePadding = 6
        appButton.configuration = c
        appButton.addAction(UIAction { [weak self] _ in self?.showApps() }, for: .touchUpInside)
        appButton.setContentHuggingPriority(.required, for: .horizontal)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let disconnect = UIButton(type: .system, primaryAction: UIAction(title: "Disconnect") { _ in
            AppModel.shared.disconnect()
        })
        disconnect.setContentHuggingPriority(.required, for: .horizontal)
        disconnect.setContentCompressionResistancePriority(.required, for: .horizontal)
        let topBar = UIStackView(arrangedSubviews: [appButton, spacer, disconnect])
        topBar.spacing = 8
        topBar.alignment = .center
        topBar.isLayoutMarginsRelativeArrangement = true
        topBar.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)

        let radioPanelContainer = container(height: Self.radioPanelHeight)
        let dspBarContainer = container(height: Self.dspBarHeight)
        let scopeContainer = container(height: nil)
        let txBarContainer = container(height: Self.txBarHeight)
        let column = UIStackView(arrangedSubviews: [topBar, radioPanelContainer, dspBarContainer,
                                                    scopeContainer, txBarContainer])
        column.axis = .vertical
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(column)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            column.topAnchor.constraint(equalTo: safe.topAnchor),
            column.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 36),
        ])

        // The panels first: setting the radio panel's app updates its
        // controls, which its XIB must have loaded (as the iPad's
        // MainViewController, which embeds before show(_:)).
        embed(radioPanel, in: radioPanelContainer)
        embed(dspBar, in: dspBarContainer)
        embed(scope, in: scopeContainer)
        embed(txBar, in: txBarContainer)
        // The spectrum half as tall as on the iPad (75 points in its XIB):
        // more room for the waterfall on small iPhones.
        if let spectrum = scope.view.subviews.first(where: { $0 is ScopeSpectrumView }),
           let height = spectrum.constraints.first(where: { $0.firstAttribute == .height && $0.secondItem == nil }) {
            height.constant = (height.constant / 2).rounded()
        }
        // Levels: levels, AINR and AGC together (no DSP sheet on the iPhone).
        radioPanel.onShowLevels = { [weak self] button in
            guard let self else { return }
            PocketLevelsViewController.present(from: button, in: self)
        }

        show(.voice)
    }

    // MARK: Apps

    /// The apps the iPhone has so far; the others show in the sheet, greyed.
    static let availableApps: Set<RadioApp> = [.voice]
    /// The apps in the sheet, in order.
    static let listedApps: [RadioApp] = [.voice, .ft8]

    private func showApps() {
        PocketModesViewController.present(from: appButton, in: self, current: app) { [weak self] app in
            self?.show(app)
        }
    }

    /// As the iPad's MainViewController.show(_:): the app's settings in the
    /// model. PHONE only for now.
    func show(_ app: RadioApp) {
        guard Self.availableApps.contains(app) else { return }
        self.app = app
        radioPanel.app = app
        model.app = app
        model.isFixedFrequencyApp = app.isFixedFrequency
        model.isDigitalApp = app.isDigital
        appButton.configuration?.attributedTitle = AttributedString(app.title, attributes: AttributeContainer([
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
        ]))
    }

    private func container(height: CGFloat?) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        if let height { v.heightAnchor.constraint(equalToConstant: height).isActive = true }
        return v
    }

    private func embed(_ child: UIViewController, in container: UIView) {
        view.layoutIfNeeded()
        addChild(child)
        child.view.frame = container.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(child.view)
        child.didMove(toParent: self)
    }
}
