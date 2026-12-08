import UIKit
import ShackCore
import X6100Kit

/// The connect screen: the radio's IP address, Connect (Cancel while
/// connecting) and the connection status. The scene delegate swaps it for
/// PHONE once the radio is connected and its firmware is 1KO125; with
/// another firmware it disconnects and this screen says why.
///
/// XIB: ConnectViewController.xib (File's Owner: ConnectViewController).
/// iconView: UIImageView, the app's icon (set in code, rounded as on the
/// Home Screen).
@MainActor
final class ConnectViewController: UIViewController, RadioObserver {
    @IBOutlet private var contentStack: UIStackView!
    @IBOutlet private var titleLabel: UILabel!
    @IBOutlet private var versionLabel: UILabel!
    @IBOutlet private var hostField: UITextField!
    @IBOutlet private var connectButton: UIButton!
    @IBOutlet private var spinner: UIActivityIndicatorView!
    @IBOutlet private var statusLabel: UILabel!
    @IBOutlet private var iconView: UIImageView?

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// Landscape on the iPad, portrait on the iPhone (the Pocket target
    /// shares this class, with its own XIB).
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscape
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        titleLabel.text = AppInfo.name
        if let iv = iconView {
            iv.image = Self.appIcon
            iv.layer.cornerCurve = .continuous
            iv.layer.cornerRadius = min(iv.bounds.width, iv.bounds.height) * 0.2237
            iv.clipsToBounds = true
        }
        versionLabel.text = "\(AppInfo.version) – \(AppInfo.tagline)"
        hostField.text = model.host
        // Above the keyboard when it shows (the XIB centres the stack with
        // a low priority).
        contentStack.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor,
                                             constant: -24).isActive = true
        radio.addObserver(self)
        show(radio.state)
    }

    /// Connect, or cancel while connecting. Return in the address field
    /// never cancels.
    @IBAction func connect(_ sender: Any) {
        if radio.isActive {
            if (sender as AnyObject) !== hostField { model.disconnect() }
            return
        }
        let host = (hostField.text ?? "").trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else {
            hostField.becomeFirstResponder()
            return
        }
        hostField.resignFirstResponder()
        do {
            try AudioSession.activate()
        } catch {
            setStatus("Audio: \(error.localizedDescription)", color: .systemRed)
            return
        }
        model.connect(to: host)
    }

    /// The app's icon as iPadOS has it (the largest of the bundle's icon
    /// files; with no files, by the icon's name in the asset catalog).
    static var appIcon: UIImage? {
        let info = Bundle.main.infoDictionary ?? [:]
        for key in ["CFBundleIcons~ipad", "CFBundleIcons"] {
            guard let icons = info[key] as? [String: Any],
                  let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] else { continue }
            let files = (primary["CFBundleIconFiles"] as? [String] ?? []).compactMap { UIImage(named: $0) }
            if let best = files.max(by: { $0.size.width * $0.scale < $1.size.width * $1.scale }) { return best }
            if let name = primary["CFBundleIconName"] as? String, let image = UIImage(named: name) { return image }
        }
        return UIImage(named: "AppIcon")
    }

    private func show(_ state: TransportState) {
        switch state {
        case .disconnected:
            setStatus("", color: .secondaryLabel)
            setBusy(false)
        case .connecting(let step):
            setStatus(step, color: .secondaryLabel)
            setBusy(true)
        case .connected:
            setStatus("Connected — checking the firmware…", color: .secondaryLabel)
            setBusy(true)
        case .failed(let reason):
            setStatus(reason, color: .systemRed)
            setBusy(false)
        }
    }

    private func setStatus(_ text: String, color: UIColor) {
        statusLabel.text = text
        statusLabel.textColor = color
    }

    private func setBusy(_ busy: Bool) {
        connectButton.setTitle(busy ? "Cancel" : "Connect", for: .normal)
        hostField.isEnabled = !busy
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    func radio(_ radio: Radio, didChangeState state: TransportState) {
        show(state)
    }

    // MARK: Firmware

    static let firmwareReleasesURL = URL(string: "https://github.com/TheMurusTeam/x6100_gui/releases")!

    /// The radio is not running 1KO125: the app does not connect.
    func showIncompatibleFirmware() {
        let a = UIAlertController(title: "Unable to connect: incompatible firmware", message: """
            This X6100 is not running the 1KO125 firmware. This initial release of Shack 6100 needs 1KO125 v1.3 or later.

            Download 1KO125, put it on the radio's SD card, start the radio from it, then connect again.
            """, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Download 1KO125…", style: .default) { _ in
            UIApplication.shared.open(Self.firmwareReleasesURL)
        })
        a.addAction(UIAlertAction(title: "OK", style: .cancel))
        present(a, animated: true)
    }
}
