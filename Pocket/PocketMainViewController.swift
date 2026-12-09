import UIKit
import ShackCore
import X6100Kit

/// The iPhone's main screen once connected:
///   - at the top the app button (PHONE, FT8…: a sheet to choose,
///     PocketModesViewController), the mute button next to it but in
///     PHONE (which has its own, by the volume), in RTTY Chan. (the channel
///     list, frequency only), and Disconnect;
///   - under it the app: PocketPhoneViewController, PocketFT8ViewController,
///     PocketNAVTEXViewController…, swapped with the app (as the iPad's
///     MainViewController swaps its app panels).
@MainActor
final class PocketMainViewController: UIViewController {
    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// The app shown; its button opens the sheet of the apps.
    private(set) var app: RadioApp = .voice
    /// BANDS shown (no radio app: the radio as in PHONE, `app` .voice).
    private(set) var showsBands = false
    private let appButton = UIButton(type: .system)
    private let muteButton = UIButton(type: .system)
    private let channelsButton = UIButton(type: .system)
    private let bodyContainer = PocketLayout.container(height: nil)
    private var body: UIViewController?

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
        muteButton.configuration = .plain()
        muteButton.addAction(UIAction { [weak self] _ in
            AppModel.shared.isMuted.toggle()
            self?.updateMuteButton()
        }, for: .touchUpInside)
        muteButton.setContentHuggingPriority(.required, for: .horizontal)
        var cc = UIButton.Configuration.gray()
        cc.title = "Chan."
        cc.cornerStyle = .medium
        cc.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        channelsButton.configuration = cc
        channelsButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            // In RTTY a channel gives the frequency only, as on the iPad.
            ChannelsViewController.present(from: self.channelsButton, in: self, frequencyOnly: true)
        }, for: .touchUpInside)
        channelsButton.setContentHuggingPriority(.required, for: .horizontal)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let disconnect = UIButton(type: .system, primaryAction: UIAction(title: "Disconnect") { _ in
            AppModel.shared.disconnect()
        })
        disconnect.setContentHuggingPriority(.required, for: .horizontal)
        disconnect.setContentCompressionResistancePriority(.required, for: .horizontal)
        let topBar = UIStackView(arrangedSubviews: [appButton, muteButton, channelsButton, spacer, disconnect])
        topBar.spacing = 8
        topBar.alignment = .center
        topBar.isLayoutMarginsRelativeArrangement = true
        topBar.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
        topBar.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let column = UIStackView(arrangedSubviews: [topBar, bodyContainer])
        column.axis = .vertical
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(column)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            column.topAnchor.constraint(equalTo: safe.topAnchor),
            column.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
        ])
        // The spots on the waterfalls (BANDS has the options), once.
        DXClusterModel.shared.start()
        show(.voice)
    }

    // MARK: Apps

    /// The apps the iPhone has; the others show in the sheet, greyed.
    static let availableApps: Set<RadioApp> = [.voice, .cw, .ft8, .rtty, .navtex, .dsc, .wefax]
    /// The apps in the sheet, in order.
    static let listedApps: [RadioApp] = [.voice, .cw, .ft8, .rtty, .navtex, .dsc, .wefax]

    private func showApps() {
        PocketModesViewController.present(from: appButton, in: self, current: app, showsBands: showsBands,
                                          onSelect: { [weak self] app in self?.show(app) },
                                          onBands: { [weak self] in self?.showBands() })
    }

    /// As the iPad's MainViewController.show(_:): the app before closed,
    /// the app's settings in the model, then its screen.
    func show(_ app: RadioApp) {
        guard Self.availableApps.contains(app) else { return }
        closeApp()
        showsBands = false
        self.app = app
        model.app = app
        model.isFixedFrequencyApp = app.isFixedFrequency
        model.isDigitalApp = app.isDigital
        // Digital modes use the station identity: read it again, it may
        // have been changed on the radio since connecting.
        if app.isDigital { radio.readStation() }
        let body: UIViewController
        switch app {
        case .ft8: body = PocketFT8ViewController()
        case .navtex: body = PocketNAVTEXViewController()
        case .dsc: body = PocketDSCViewController()
        case .wefax: body = PocketWEFAXViewController()
        case .rtty: body = PocketRTTYViewController()
        case .cw: body = PocketCWViewController()
        default: body = PocketPhoneViewController()
        }
        show(body, title: app.title)
    }

    /// BANDS: the DX Cluster and propagation panels, the radio as in PHONE
    /// (its mode and filter, no transmitting), with the mute button.
    func showBands() {
        closeApp()
        showsBands = true
        app = .voice
        model.app = .voice
        model.isFixedFrequencyApp = false
        model.isDigitalApp = false
        show(PocketBandsViewController(), title: "BANDS")
    }

    private func show(_ body: UIViewController, title: String) {
        self.body = body
        PocketLayout.embed(body, in: bodyContainer, parent: self)
        appButton.configuration?.attributedTitle = AttributedString(title, attributes: AttributeContainer([
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
        ]))
        muteButton.isHidden = app == .voice && !showsBands
        channelsButton.isHidden = app != .rtty
        updateMuteButton()
    }

    /// The speaker, as the radio panel's: waves when on, crossed out when muted.
    private func updateMuteButton() {
        let muted = model.isMuted
        muteButton.configuration?.image = UIImage(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 20))
        muteButton.accessibilityLabel = muted ? "Unmute" : "Mute"
    }

    /// Closes the app shown (it gives the radio back): before another app,
    /// or when disconnecting.
    func closeApp() {
        (body as? PocketAppBody)?.appWillClose()
        if let body { PocketLayout.remove(body) }
        body = nil
    }
}
