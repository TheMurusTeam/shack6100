import AppKit
import X6100Kit

/// QRZ.COM pages: one window, a tab per callsign (macOS window tabs). A
/// call already open comes to the front instead of a new tab. Not logged
/// in (QRZ.COM shows less without an account).
@MainActor
enum QRZ {
    private static var tabs: [String: WebSheetController] = [:]

    /// The menu item for a call: "Show IK1ABC on QRZ.COM".
    static func menuItem(for call: String) -> NSMenuItem {
        let item = NSMenuItem(title: "Show \(call) on QRZ.COM", action: #selector(QRZMenuTarget.show(_:)), keyEquivalent: "")
        item.target = QRZMenuTarget.shared
        item.representedObject = call
        return item
    }

    /// Adds "Show … on QRZ.COM" at the top of a menu when `text` holds a
    /// call (a word, a selection, a field's text).
    static func addItem(to menu: NSMenu, from text: String) {
        guard let call = Callsign.first(in: text) else { return }
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(menuItem(for: call), at: 0)
    }

    static func show(_ text: String) {
        guard let call = Callsign.base(text) ?? Callsign.first(in: text), let url = Callsign.qrzURL(call) else {
            NSSound.beep()
            return
        }
        if let c = tabs[call], let w = c.window {
            w.makeKeyAndOrderFront(nil)
            return
        }
        let c = WebSheetController(url: url)
        guard let w = c.makeWindow(title: "\(call) · QRZ.COM") else { return }
        w.tabbingIdentifier = "QRZ"
        w.tabbingMode = .preferred
        c.onClose = { tabs[call] = nil }
        if let other = tabs.values.compactMap(\.window).first(where: \.isVisible) {
            other.addTabbedWindow(w, ordered: .above)
        } else {
            w.setFrameAutosaveName("QRZWindow")
            if !w.setFrameUsingName("QRZWindow") { w.center() }
        }
        tabs[call] = c
        w.makeKeyAndOrderFront(nil)
    }

    /// Radio menu › Look Up Callsign… (⌘L): asks for a call.
    static func askAndShow() {
        let a = NSAlert()
        a.messageText = "Look Up Callsign"
        a.informativeText = "Shows the callsign on QRZ.COM."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = "IK1ABC"
        a.accessoryView = field
        a.addButton(withTitle: "Show")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        let done: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .alertFirstButtonReturn else { return }
            let text = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return }
            show(text)
        }
        if let w = NSApp.mainWindow ?? NSApp.keyWindow, w.attachedSheet == nil {
            a.beginSheetModal(for: w, completionHandler: done)
        } else {
            done(a.runModal())
        }
    }
}

/// The target of the menu items (NSMenuItem needs an object).
@MainActor
final class QRZMenuTarget: NSObject {
    static let shared = QRZMenuTarget()
    @objc func show(_ sender: NSMenuItem) {
        if let call = sender.representedObject as? String { QRZ.show(call) }
    }
}
