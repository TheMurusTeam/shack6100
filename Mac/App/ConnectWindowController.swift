import AppKit
import ShackCore
import X6100Kit

/// The window shown at launch: logo, connection type (USB / NETWORK) and
/// the connection controls. When the radio is connected and its firmware
/// is 1KO125 (the CAT extensions answer, 7E 05) it calls `onConnected`, and
/// the app delegate swaps it for the main window. Another firmware: the
/// connection is closed and an alert says why (2026-12-06; before, the app
/// ran as a receiver).
///
/// XIB: ConnectWindow.xib (File's Owner: ConnectWindowController,
/// outlet `window` → the window). All outlets are optional:
///   - logoView:        NSImageView (with no image, the app icon is shown)
///   - typeSelector:    NSSegmentedControl, 2 segments: USB, NETWORK
///                      → action connectionTypeChanged(_:)
///   - hostField:       NSTextField (radio IP)  → action connect(_:)
///   - connectButton:   NSButton                → action connect(_:)
///   - statusLabel:     NSTextField (Label)
///   - progressIndicator: NSProgressIndicator (Spinning, Display When Stopped off)
///   - a button → openFirmwareReleases(_:): the 1KO125 releases on GitHub
///
/// Without the XIB a plain window is built in code so the app always works.
@MainActor
final class ConnectWindowController: NSWindowController, RadioObserver {
    @IBOutlet weak var logoView: NSImageView?
    @IBOutlet weak var typeSelector: NSSegmentedControl?
    @IBOutlet weak var hostField: NSTextField?
    @IBOutlet weak var connectButton: NSButton?
    @IBOutlet weak var statusLabel: NSTextField?
    @IBOutlet weak var progressIndicator: NSProgressIndicator?

    /// Called once the radio is connected.
    var onConnected: (() -> Void)?

    private enum ConnectionType: Int { case usb = 0, network = 1 }

    /// A single Return can reach both the address field and a default
    /// Connect button: a cancel right after starting is that echo, ignored.
    private var connectStartedAt = 0.0
    /// Connected, waiting for the firmware check.
    private var checkingFirmware = false

    private var model: AppModel { .shared }
    private var radio: Radio { AppModel.shared.radio }

    static let nibName = "ConnectWindow"

    /// The 1KO125 firmware's releases.
    static let firmwareReleasesURL = URL(string: "https://github.com/TheMurusTeam/x6100_gui/releases")!

    @IBAction func openFirmwareReleases(_ sender: Any?) {
        NSWorkspace.shared.open(Self.firmwareReleasesURL)
    }

    convenience init() {
        if Bundle.main.path(forResource: Self.nibName, ofType: "nib") != nil {
            self.init(windowNibName: Self.nibName)
        } else {
            self.init(window: nil)
            buildFallbackWindow()
        }
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        setUp()
    }

    private func setUp() {
        // Position: the window's Autosave name (Attributes inspector)
        // brings back where it was last; only without a saved frame is it
        // centred. Cascading would move it off the saved place.
        shouldCascadeWindows = false
        if let window, window.frameAutosaveName.isEmpty || !window.setFrameUsingName(window.frameAutosaveName) {
            window.center()
        }
        if let logoView, logoView.image == nil {
            logoView.image = NSApp.applicationIconImage
        }
        if let typeSelector {
            typeSelector.segmentCount = 2
            if typeSelector.label(forSegment: 0)?.isEmpty ?? true { typeSelector.setLabel("USB", forSegment: 0) }
            if typeSelector.label(forSegment: 1)?.isEmpty ?? true { typeSelector.setLabel("NETWORK", forSegment: 1) }
            typeSelector.setEnabled(false, forSegment: ConnectionType.usb.rawValue)   // not yet
            typeSelector.selectedSegment = ConnectionType.network.rawValue
        }
        hostField?.stringValue = model.host
        hostField?.placeholderString = "Radio IP address"
        progressIndicator?.isDisplayedWhenStopped = false
        radio.addObserver(self)
        show(radio.state)
    }

    // MARK: Actions

    @IBAction func connectionTypeChanged(_ sender: NSSegmentedControl) {
        // Only NETWORK exists for now.
        sender.selectedSegment = ConnectionType.network.rawValue
    }

    /// Connect, or cancel while connecting.
    @IBAction func connect(_ sender: Any?) {
        let now = ProcessInfo.processInfo.systemUptime
        if radio.isActive {
            // Return in the address field never cancels.
            if sender as AnyObject? !== hostField, now - connectStartedAt > 0.5 { model.disconnect() }
            return
        }
        let host = (hostField?.stringValue ?? model.host).trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else {
            if let hostField { window?.makeFirstResponder(hostField) }
            NSSound.beep()
            return
        }
        connectStartedAt = now
        model.connect(to: host)
    }

    // MARK: State

    private func show(_ state: TransportState) {
        switch state {
        case .disconnected:
            setStatus("", color: .secondaryLabelColor)
            setBusy(false)
        case .connecting(let step):
            setStatus(step, color: .secondaryLabelColor)
            setBusy(true)
        case .connected(let name):
            setStatus("Connected — \(name)", color: .systemGreen)
            setBusy(false)
        case .failed(let reason):
            setStatus(reason, color: .systemRed)
            setBusy(false)
        }
    }

    private func setStatus(_ text: String, color: NSColor) {
        statusLabel?.stringValue = text
        statusLabel?.textColor = color
    }

    private func setBusy(_ busy: Bool) {
        connectButton?.title = busy ? "Cancel" : "Connect"
        hostField?.isEnabled = !busy
        typeSelector?.isEnabled = !busy
        if busy { progressIndicator?.startAnimation(nil) } else { progressIndicator?.stopAnimation(nil) }
    }

    func radio(_ radio: Radio, didChangeState state: TransportState) {
        show(state)
        if state.isConnected {
            checkingFirmware = true
            setStatus("Connected — checking the firmware…", color: .secondaryLabelColor)
            setBusy(true)
            firmwareKnown()
        } else {
            checkingFirmware = false
        }
    }

    func radioDidCheckFirmware(_ radio: Radio) { firmwareKnown() }

    // MARK: Firmware

    /// 1KO125: on to the main window. Another firmware: disconnect and say
    /// why.
    private func firmwareKnown() {
        guard checkingFirmware, radio.state.isConnected, let ok = radio.supportsBusy else { return }
        checkingFirmware = false
        if ok {
            onConnected?()
            return
        }
        model.disconnect()
        showIncompatibleFirmware()
    }

    private func showIncompatibleFirmware() {
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = "Unable to connect: incompatible firmware"
        a.informativeText = """
            This X6100 is not running the 1KO125 firmware. This initial release of Shack 6100 needs \(FirmwareCheck.required) or later.

            Download 1KO125, put it on the radio's SD card, start the radio from it, then connect again.
            """
        a.addButton(withTitle: "Download 1KO125…")
        a.addButton(withTitle: "OK")
        let done: (NSApplication.ModalResponse) -> Void = { r in
            if r == .alertFirstButtonReturn { NSWorkspace.shared.open(Self.firmwareReleasesURL) }
        }
        if let w = window, w.isVisible {
            a.beginSheetModal(for: w, completionHandler: done)
        } else {
            done(a.runModal())
        }
    }

    /// Back from the main window: ready for a new connection.
    func prepareForReconnect() {
        hostField?.stringValue = model.host
        show(radio.state)
    }

    // MARK: Fallback window (no XIB yet)

    private func buildFallbackWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = AppInfo.name
        let content = NSView()
        window.contentView = content

        let logo = NSImageView()
        logo.imageScaling = .scaleProportionallyUpOrDown
        let selector = NSSegmentedControl(labels: ["USB", "NETWORK"], trackingMode: .selectOne,
                                          target: self, action: #selector(connectionTypeChanged(_:)))
        let host = NSTextField(string: "")
        host.target = self
        host.action = #selector(connect(_:))
        let button = NSButton(title: "Connect", target: self, action: #selector(connect(_:)))
        button.bezelStyle = .rounded
        let status = NSTextField(labelWithString: "")
        status.alignment = .center
        status.lineBreakMode = .byTruncatingTail
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small

        let row = NSStackView(views: [host, button, spinner])
        row.orientation = .horizontal
        row.spacing = 8
        let stack = NSStackView(views: [logo, selector, row, status])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -40),
            logo.widthAnchor.constraint(equalToConstant: 96),
            logo.heightAnchor.constraint(equalToConstant: 96),
            host.widthAnchor.constraint(equalToConstant: 180),
            status.widthAnchor.constraint(equalToConstant: 360),
        ])

        self.window = window
        logoView = logo
        typeSelector = selector
        hostField = host
        connectButton = button
        statusLabel = status
        progressIndicator = spinner
        setUp()
    }
}
