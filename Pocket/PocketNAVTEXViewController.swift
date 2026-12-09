import UIKit
import ShackCore
import X6100Kit

/// NAVTEX on the iPhone (listening only), top to bottom:
///   - the compact radio strip, with the small analog S-meter
///     (PocketRadioStripRX.xib);
///   - a small scope (the iPad's ScopeViewController, spectrum halved);
///   - the NAVTEX panel: the iPad's NAVTEXContextViewController with
///     PocketNAVTEXPanel.xib (frequency, scan, wait, clear; the bulletins,
///     the one open and the plain text as three pages).
@MainActor
final class PocketNAVTEXViewController: UIViewController, PocketAppBody {
    private let strip = RadioPanelViewController(nibName: "PocketRadioStripRX", bundle: nil)
    private let scope = ScopeViewController(nibName: "ScopeViewController", bundle: nil)
    private let panel = NAVTEXContextViewController(nibName: "PocketNAVTEXPanel", bundle: nil)

    private static let stripHeight: CGFloat = 50
    private static let scopeHeight: CGFloat = 100

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let stripContainer = PocketLayout.container(height: Self.stripHeight)
        let scopeContainer = PocketLayout.container(height: Self.scopeHeight)
        let panelContainer = PocketLayout.container(height: nil)
        PocketLayout.column([stripContainer, scopeContainer, panelContainer], in: view)

        strip.app = .navtex     // before its view loads: no PHONE controls, no scan
        PocketLayout.embed(strip, in: stripContainer, parent: self)
        PocketLayout.embed(scope, in: scopeContainer, parent: self)
        PocketLayout.halveSpectrum(of: scope)
        PocketLayout.embed(panel, in: panelContainer, parent: self)
        strip.onShowLevels = { [weak self] button in
            guard let self else { return }
            PocketLevelsViewController.present(from: button, in: self)
        }
    }

    func appWillClose() {
        panel.appWillClose()
    }
}
