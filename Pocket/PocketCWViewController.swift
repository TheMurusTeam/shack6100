import UIKit
import ShackCore
import X6100Kit

/// CW on the iPhone, receive only (as on the iPad), top to bottom:
///   - the compact radio strip with a tuning row (step, − and +):
///     PocketRadioStripTune.xib;
///   - the radio's scope (the iPad's ScopeViewController, spectrum halved),
///     to find the signals on the band;
///   - the CW panel: the iPad's CWContextViewController with
///     PocketCWPanel.xib: the audio zoom around the pitch (tap a signal to
///     bring it onto the pitch, drag to move it), speed and tone, clear,
///     the decoder's threshold and the decoded text.
/// Opening it puts the radio in CW with 500 Hz on the pitch (the panel).
@MainActor
final class PocketCWViewController: UIViewController, PocketAppBody {
    private let strip = RadioPanelViewController(nibName: "PocketRadioStripTune", bundle: nil)
    private let scope = ScopeViewController(nibName: "ScopeViewController", bundle: nil)
    private let panel = CWContextViewController(nibName: "PocketCWPanel", bundle: nil)

    private static let stripHeight: CGFloat = 92
    private static let scopeHeight: CGFloat = 200

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let stripContainer = PocketLayout.container(height: Self.stripHeight)
        let scopeContainer = PocketLayout.container(height: Self.scopeHeight)
        let panelContainer = PocketLayout.container(height: nil)
        PocketLayout.column([stripContainer, scopeContainer, panelContainer], in: view)

        strip.app = .cw         // before its view loads: no PHONE controls, no scan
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
