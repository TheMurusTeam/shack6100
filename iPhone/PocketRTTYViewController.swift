import UIKit
import ShackCore
import X6100Kit

/// RTTY on the iPhone, receive only, top to bottom:
///   - the compact radio strip with a tuning row (step, − and +):
///     PocketRadioStripTune.xib;
///   - the radio's scope (the iPad's ScopeViewController, spectrum halved),
///     to find the stations (a contest);
///   - the RTTY panel: the iPad's RTTYContextViewController with
///     PocketRTTYPanel.xib: the tuning display (tap a signal to centre it,
///     drag to move it), preset, baud, shift, polarity, USOS, clear and the
///     received text. No TX text and no TX bar: the panel never transmits.
@MainActor
final class PocketRTTYViewController: UIViewController, PocketAppBody {
    private let strip = RadioPanelViewController(nibName: "PocketRadioStripTune", bundle: nil)
    private let scope = ScopeViewController(nibName: "ScopeViewController", bundle: nil)
    private let panel = RTTYContextViewController(nibName: "PocketRTTYPanel", bundle: nil)

    private static let stripHeight: CGFloat = 92
    private static let scopeHeight: CGFloat = 100

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let stripContainer = PocketLayout.container(height: Self.stripHeight)
        let scopeContainer = PocketLayout.container(height: Self.scopeHeight)
        let panelContainer = PocketLayout.container(height: nil)
        PocketLayout.column([stripContainer, scopeContainer, panelContainer], in: view)

        strip.app = .rtty       // before its view loads: no PHONE controls, no scan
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
