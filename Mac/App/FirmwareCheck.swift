import AppKit
import X6100Kit

/// The firmware check after connecting (X6100Kit: 7E 05, see
/// `Radio.hasFirmwareExtensions`): without the 1KO125 CAT extensions the
/// app is a receiver. A sheet over the main window says what is off.
@MainActor
enum FirmwareCheck {
    static let required = "1KO125 v1.3"

    /// For a TX button's tooltip: why it is off, nil if it is not for this.
    static func transmitNote(_ radio: Radio) -> String? {
        radio.state.isConnected && radio.supportsBusy == false
            ? "Transmitting needs the \(required) firmware (see the alert at connection)" : nil
    }

    static func showAlert(over window: NSWindow) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.icon = NSImage(named: NSImage.cautionName)        // the system's alert triangle
        a.messageText = "Full functions need the \(required) firmware"
        a.informativeText = """
            This radio's firmware does not have the 1KO125 CAT extensions, so the app works as a receiver only. \
            To have everything, for now, install \(required) or later on the radio.

            Turned off:
            • Transmitting (voice, RTTY, FT8/FT4, SSTV): over the network this firmware would put the radio's \
            microphone on the air, not the Mac's audio, and would stay in TX if the Mac went away
            • Filter editing (also the FT8 filter and the AM filter of the broadcast scan)
            • Notch (DNF) and AGC

            Not available:
            • DX Cluster, RBN and the Activity tab, macros with your callsign and locator, your position on the \
            propagation maps: they need the station's identity read from the radio
            • The attenuator's state may not match the radio's
            • The app does not pause when an app is opened on the radio: close the radio's apps before using it
            """
        a.accessoryView = downloadLink()
        a.addButton(withTitle: "OK")
        a.beginSheetModal(for: window)
    }

    static let downloadURL = URL(string: "https://github.com/TheMurusTeam/x6100_gui/releases")!

    /// A clickable link under the text (opens the browser).
    private static func downloadLink() -> NSView {
        let f = NSTextField(labelWithString: "")
        f.isSelectable = true
        f.allowsEditingTextAttributes = true       // so the link is clickable
        f.attributedStringValue = NSAttributedString(
            string: "Download latest 1KO125 firmware for Xiegu X6100",
            attributes: [.link: downloadURL, .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
                         .underlineStyle: NSUnderlineStyle.single.rawValue])
        f.sizeToFit()
        f.toolTip = downloadURL.absoluteString
        return f
    }
}
