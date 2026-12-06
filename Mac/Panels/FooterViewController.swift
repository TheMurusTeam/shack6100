import AppKit
import X6100Kit

/// Footer: connection (address, Connect/Disconnect, status), messages,
/// and on the right the TX bar of the open app (each app has its own:
/// PhoneTXBarViewController for PHONE, RTTY's for RTTY…).
///
/// XIB: FooterViewController.xib
///   - hostField:      NSTextField           → action hostEntered(_:)
///   - connectButton:  NSButton              → action toggleConnection(_:)
///   - statusLabel:    NSTextField (Label): the connection state only
///   - txBarContainer: Custom View, where the app's TX bar goes (it is
///                     resized to fill it)
final class FooterViewController: PanelViewController {
    @IBOutlet weak var hostField: NSTextField?
    @IBOutlet weak var connectButton: NSButton?
    @IBOutlet weak var statusLabel: NSTextField?
    @IBOutlet weak var txBarContainer: NSView?

    private var txBar: PanelViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        hostField?.stringValue = model.host
        hostField?.placeholderString = "Radio IP address"
        radio(radio, didChangeState: radio.state)
    }

    /// Puts `bar` in place of the current TX bar (nil: none, for apps
    /// that do not transmit yet).
    func showTXBar(_ bar: PanelViewController?) {
        _ = view    // outlets
        txBar?.panelWillClose()
        txBar?.view.removeFromSuperview()
        txBar = bar
        guard let bar, let container = txBarContainer else { return }
        let v = bar.view
        v.frame = container.bounds
        v.autoresizingMask = [.width, .height]
        container.addSubview(v)
    }

    /// Return in the address field connects (it never disconnects).
    @IBAction func hostEntered(_ sender: NSTextField) {
        if !radio.isActive { connect() }
    }

    @IBAction func toggleConnection(_ sender: Any?) {
        if radio.isActive {
            model.disconnect()
        } else {
            connect()
        }
    }

    private func connect() {
        let host = hostField?.stringValue ?? model.host
        guard !host.trimmingCharacters(in: .whitespaces).isEmpty else {
            if let hostField { view.window?.makeFirstResponder(hostField) }
            NSSound.beep()
            return
        }
        model.connect(to: host)
    }

    private func setStatus(_ text: String, color: NSColor) {
        statusLabel?.stringValue = text
        statusLabel?.textColor = color
    }

    // MARK: RadioObserver

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        switch state {
        case .disconnected:
            setStatus("Disconnected", color: .secondaryLabelColor)
            connectButton?.title = "Connect"
        case .connecting(let step):
            setStatus(step, color: .secondaryLabelColor)
            connectButton?.title = "Disconnect"
        case .connected(let name):
            setStatus("Connected — \(name)", color: .systemGreen)
            connectButton?.title = "Disconnect"
        case .failed(let reason):
            setStatus(reason, color: .systemRed)
            connectButton?.title = "Connect"
        }
    }

    override func radio(_ radio: Radio, audioDidFail message: String) {
        setStatus("Connected — no audio: \(message)", color: .systemOrange)
    }
}
