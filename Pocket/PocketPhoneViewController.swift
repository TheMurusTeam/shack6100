import UIKit
import ShackCore
import X6100Kit

/// PHONE on the iPhone, top to bottom:
///   - the radio panel: the iPad's RadioPanelViewController with the
///     iPhone's XIB (PocketRadioPanel.xib);
///   - the quick DSP buttons ATT, PRE, NB, NR, AINR: the iPad's
///     DSPViewController with a XIB of its own (PocketDSPBar.xib);
///   - the scope (the iPad's ScopeViewController and XIB), taking the
///     height left, its spectrum half as tall as on the iPad;
///   - the TX bar: the iPad's PhoneTXBarViewController with the iPhone's
///     XIB (PocketPhoneTXBar.xib).
/// Only containers, laid out in code; the panels are the iPad's.
@MainActor
final class PocketPhoneViewController: UIViewController {
    private let radioPanel = RadioPanelViewController(nibName: "PocketRadioPanel", bundle: nil)
    private let dspBar = DSPViewController(nibName: "PocketDSPBar", bundle: nil)
    private let scope = ScopeViewController(nibName: "ScopeViewController", bundle: nil)
    private let txBar = PhoneTXBarViewController(nibName: "PocketPhoneTXBar", bundle: nil)

    /// The XIBs' heights.
    private static let radioPanelHeight: CGFloat = 346
    private static let dspBarHeight: CGFloat = 44
    private static let txBarHeight: CGFloat = 64

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let radioPanelContainer = PocketLayout.container(height: Self.radioPanelHeight)
        let dspBarContainer = PocketLayout.container(height: Self.dspBarHeight)
        let scopeContainer = PocketLayout.container(height: nil)
        let txBarContainer = PocketLayout.container(height: Self.txBarHeight)
        PocketLayout.column([radioPanelContainer, dspBarContainer, scopeContainer, txBarContainer], in: view)

        // The panels first: setting the radio panel's app updates its
        // controls, which its XIB must have loaded.
        PocketLayout.embed(radioPanel, in: radioPanelContainer, parent: self)
        PocketLayout.embed(dspBar, in: dspBarContainer, parent: self)
        PocketLayout.embed(scope, in: scopeContainer, parent: self)
        PocketLayout.embed(txBar, in: txBarContainer, parent: self)
        PocketLayout.halveSpectrum(of: scope)
        // Levels: levels, AINR and AGC together (no DSP sheet on the iPhone).
        radioPanel.onShowLevels = { [weak self] button in
            guard let self else { return }
            PocketLevelsViewController.present(from: button, in: self)
        }
        radioPanel.app = .voice
        // Coming from another app: the mode and filter of the band (as the
        // iPad's PhoneContextViewController, which the iPhone has not).
        AppModel.shared.session.enterPhone()
    }
}

/// An app's screen that must give the radio back when it closes (FT8,
/// NAVTEX…), as the iPad's AppPanel.appWillClose.
@MainActor
protocol PocketAppBody: AnyObject {
    func appWillClose()
}

/// The containers of the iPhone's screens: plain views in a column, the
/// panels embedded in them filling them (autoresizing, as the iPad's).
@MainActor
enum PocketLayout {
    static func container(height: CGFloat?) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        if let height { v.heightAnchor.constraint(equalToConstant: height).isActive = true }
        return v
    }

    /// `views` top to bottom, filling `parent`.
    @discardableResult
    static func column(_ views: [UIView], in parent: UIView) -> UIStackView {
        let column = UIStackView(arrangedSubviews: views)
        column.axis = .vertical
        column.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            column.topAnchor.constraint(equalTo: parent.topAnchor),
            column.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
        return column
    }

    /// The container at its real size first: the child's constraints would
    /// not fit a zero size.
    static func embed(_ child: UIViewController, in container: UIView, parent: UIViewController) {
        parent.view.layoutIfNeeded()
        parent.addChild(child)
        child.view.frame = container.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(child.view)
        child.didMove(toParent: parent)
    }

    /// The spectrum half as tall as on the iPad (75 points in its XIB):
    /// more room for the waterfall on small iPhones.
    static func halveSpectrum(of scope: ScopeViewController) {
        if let spectrum = scope.view.subviews.first(where: { $0 is ScopeSpectrumView }),
           let height = spectrum.constraints.first(where: { $0.firstAttribute == .height && $0.secondItem == nil }) {
            height.constant = (height.constant / 2).rounded()
        }
    }

    static func remove(_ child: UIViewController) {
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
    }
}
