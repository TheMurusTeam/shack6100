import UIKit
import ShackCore
import X6100Kit

/// FT8 / FT4 / FT2 on the iPhone, top to bottom:
///   - a very compact radio strip: the iPad's RadioPanelViewController with
///     PocketRadioStrip.xib (S-meter, frequency, mute, ATU, Levels);
///   - the FT8 audio waterfall (the FTx panel's `scopePanel`);
///   - the FTx panel: the iPad's FTxContextViewController with
///     PocketFTxPanel.xib (mode, band, show, Tx message, the messages,
///     Auto, Hold, Clear, Map; the PSK Reporter map in a sheet);
///   - the TX bar: the iPad's FTxTXBarViewController with PocketFTxTXBar.xib.
@MainActor
final class PocketFT8ViewController: UIViewController, PocketAppBody {
    private let strip = RadioPanelViewController(nibName: "PocketRadioStrip", bundle: nil)
    private let panel = FTxContextViewController(nibName: "PocketFTxPanel", bundle: nil)
    private lazy var txBar = FTxTXBarViewController(panel: panel, nibName: "PocketFTxTXBar")

    private static let stripHeight: CGFloat = 50
    private static let waterfallHeight: CGFloat = 110
    private static let txBarHeight: CGFloat = 120

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let stripContainer = PocketLayout.container(height: Self.stripHeight)
        let waterfallContainer = PocketLayout.container(height: Self.waterfallHeight)
        let panelContainer = PocketLayout.container(height: nil)
        let txBarContainer = PocketLayout.container(height: Self.txBarHeight)
        PocketLayout.column([stripContainer, waterfallContainer, panelContainer, txBarContainer], in: view)

        strip.app = .ft8        // before its view loads: no PHONE controls, no scan
        PocketLayout.embed(strip, in: stripContainer, parent: self)
        // The panel first: it starts the app and makes the waterfall.
        PocketLayout.embed(panel, in: panelContainer, parent: self)
        if let waterfall = panel.scopePanel { PocketLayout.embed(waterfall, in: waterfallContainer, parent: self) }
        PocketLayout.embed(txBar, in: txBarContainer, parent: self)

        strip.onShowLevels = { [weak self] button in
            guard let self else { return }
            PocketLevelsViewController.present(from: button, in: self)
        }
        panel.onShowMap = { [weak self] in
            guard let self else { return }
            PocketMapViewController.present(panel: self.panel, in: self)
        }
    }

    /// Leaving FT8 (another app, or disconnecting): the panel gives the
    /// radio back, as on the iPad.
    func appWillClose() {
        panel.appWillClose()
    }
}

/// The PSK Reporter map in a sheet (the FTx panel builds it here).
@MainActor
final class PocketMapViewController: UIViewController {
    private weak var panel: FTxContextViewController?

    static func present(panel: FTxContextViewController, in host: UIViewController) {
        let vc = PocketMapViewController()
        vc.panel = panel
        vc.modalPresentationStyle = .pageSheet
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        host.present(vc, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let container = UIView(frame: view.bounds.inset(by: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)))
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(container)
        panel?.showMap(in: container)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        panel?.layOutMap()
    }
}
