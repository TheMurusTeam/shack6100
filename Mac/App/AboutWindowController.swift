import AppKit
import ShackCore

/// App menu › About Shack 6100: icon, name, version, copyright and the
/// credits (Credits.rtf in the app's resources, edited with TextEdit).
/// The texts are the XIB's: the code sets only the version (from the
/// bundle) and the icon.
///
/// XIB: AboutWindowController.xib
///   - iconView:      NSImageView, the app's icon (set in code)
///   - versionLabel:  NSTextField, "Version 0.1 (1)" (set in code)
///   - name, tagline, copyright, window title: as written in the XIB
///   - creditsView:   NSTextView in a scroll view, read only, the credits
///   - website link:  NSButton → openWebsite(_:)
@MainActor
final class AboutWindowController: NSWindowController {
    @IBOutlet weak var iconView: NSImageView?
    @IBOutlet weak var nameLabel: NSTextField?
    @IBOutlet weak var taglineLabel: NSTextField?
    @IBOutlet weak var versionLabel: NSTextField?
    @IBOutlet weak var copyrightLabel: NSTextField?
    @IBOutlet var creditsView: NSTextView?

    static let website = URL(string: "https://www.murusfirewall.com/shack6100")!

    private static var shared: AboutWindowController?

    /// Shows the window (one, brought to the front if open).
    static func show() {
        let c = shared ?? AboutWindowController()
        shared = c
        c.showWindow(nil)
        c.window?.center()
        c.window?.makeKeyAndOrderFront(nil)
    }

    override var windowNibName: NSNib.Name? { "AboutWindowController" }

    override func windowDidLoad() {
        super.windowDidLoad()
        iconView?.image = NSApp.applicationIconImage
        versionLabel?.stringValue = AppInfo.version
        loadCredits()
    }

    private func loadCredits() {
        guard let tv = creditsView else { return }
        tv.isEditable = false
        tv.isSelectable = true
        tv.textContainerInset = NSSize(width: 8, height: 8)
        if let url = Bundle.main.url(forResource: "Credits", withExtension: "rtf"),
           let text = try? NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                               documentAttributes: nil) {
            tv.textStorage?.setAttributedString(text)
        }
        // The RTF's colours are for a light page: follow the system's text colour.
        if let ts = tv.textStorage {
            ts.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: ts.length)) { v, r, _ in
                if v == nil || (v as? NSColor) == .black { ts.addAttribute(.foregroundColor, value: NSColor.labelColor, range: r) }
            }
        }
        // The addresses become links.
        if let ts = tv.textStorage, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for m in detector.matches(in: ts.string, range: NSRange(location: 0, length: ts.length)) {
                if let url = m.url { ts.addAttribute(.link, value: url, range: m.range) }
            }
        }
        tv.scroll(.zero)
    }

    @IBAction func openWebsite(_ sender: Any?) {
        NSWorkspace.shared.open(Self.website)
    }
}
