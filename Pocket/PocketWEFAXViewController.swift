import UIKit
import ShackCore
import X6100Kit

/// WEFAX on the iPhone (receive only), top to bottom:
///   - the compact radio strip, with the small analog S-meter
///     (PocketRadioStripRX.xib);
///   - a small scope (the iPad's ScopeViewController, spectrum halved), with
///     the tuning in view;
///   - the WEFAX panel: the iPad's WEFAXContextViewController with
///     PocketWEFAXPanel.xib (station, Auto / Manual RX, clear, align, tilt,
///     slant, denoise, zoom; the fax and the schedule as two pages).
@MainActor
final class PocketWEFAXViewController: UIViewController, PocketAppBody {
    private let strip = RadioPanelViewController(nibName: "PocketRadioStripRX", bundle: nil)
    private let scope = ScopeViewController(nibName: "ScopeViewController", bundle: nil)
    private let panel = WEFAXContextViewController(nibName: "PocketWEFAXPanel", bundle: nil)

    private static let stripHeight: CGFloat = 50
    private static let scopeHeight: CGFloat = 80

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let stripContainer = PocketLayout.container(height: Self.stripHeight)
        let scopeContainer = PocketLayout.container(height: Self.scopeHeight)
        let panelContainer = PocketLayout.container(height: nil)
        PocketLayout.column([stripContainer, scopeContainer, panelContainer], in: view)

        strip.app = .wefax      // before its view loads: no PHONE controls, no scan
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
