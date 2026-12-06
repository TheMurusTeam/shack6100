import AppKit
import ShackCore
import X6100Kit

/// The main window, loaded from MainWindow.xib. It only places the panels:
/// each container view in the XIB receives the view of its panel
/// controller, which fills it.
///
/// XIB: MainWindow.xib
///   File's Owner: MainWindowController, outlet `window` → the window
///   Five Custom Views (plain NSView), top to bottom:
///   - appsContainer
///   - radioContainer
///   - scopeContainer
///   - contextContainer
///   - footerContainer
///
/// The window can be resized between `minContentSize` (the XIB's) and
/// `maxFrameSize` (the largest MacBook Pro, "More Space"); the green button
/// zooms (no full screen). Apps, radio panel and footer follow the width
/// (XIB autoresizing); scope and context panel are placed in code
/// (`layOut`), again at every resize:
///   - PHONE, CW: the context panel keeps its XIB height at the bottom,
///     the scope takes the rest (in PHONE less the broadcast strip at its
///     top: BroadcastBarViewController, 40 points);
///   - digital apps: the scope is `digitalScopeHeight` tall at the top, the
///     context panel (their main view) takes the rest;
///   - narrow scope (DSC, NAVTEX: the XIB's half width; SSTV: half the
///     width): the scope over the context panel's top left corner.
/// Margins and gaps are the XIB's.
@MainActor
final class MainWindowController: NSWindowController {
    @IBOutlet weak var appsContainer: NSView?
    @IBOutlet weak var radioContainer: NSView?
    @IBOutlet weak var scopeContainer: NSView?
    @IBOutlet weak var contextContainer: NSView?
    @IBOutlet weak var footerContainer: NSView?

    private let apps = AppsViewController()
    private let radioPanel = RadioPanelViewController()
    private let scope = ScopeViewController()
    private let footer = FooterViewController()
    private let broadcastBar = BroadcastBarViewController()
    private var context: PanelViewController?

    /// Scope height in the digital apps (points).
    static let digitalScopeHeight: CGFloat = 150
    /// The smallest window content (the XIB's) and the largest window: the
    /// 16" MacBook Pro screen at "More Space" (looks like 2056 × 1329).
    static let minContentSize = NSSize(width: 1024, height: 768)
    static let maxFrameSize = NSSize(width: 2056, height: 1329)

    /// The XIB's layout, measured once: margins, gaps, heights.
    private struct Metrics {
        var side: CGFloat            // scope and context, left and right
        var scopeTopInset: CGFloat   // content top to scope top
        var contextBottom: CGFloat   // content bottom to context bottom
        var gap: CGFloat             // between scope and context
        var phoneContextHeight: CGFloat
        var narrowScopeWidth: CGFloat
    }
    private var metrics: Metrics?
    private var currentApp: RadioApp = .voice

    convenience init() {
        self.init(window: nil)
    }

    override var windowNibName: NSNib.Name? { "MainWindow" }

    override func windowDidLoad() {
        super.windowDidLoad()
        embed(apps, in: appsContainer)
        embed(radioPanel, in: radioContainer)
        embed(scope, in: scopeContainer)
        embed(footer, in: footerContainer)
        if let s = scopeContainer?.frame, let c = contextContainer?.frame,
           let content = window?.contentView {
            // Measured on the XIB's containers, which may already follow a
            // saved window size: the context keeps its height (XIB), the
            // scope stretches, margins and gaps stay.
            let gap = s.minY - c.maxY
            metrics = Metrics(side: s.minX, scopeTopInset: content.bounds.height - s.maxY, contextBottom: c.minY,
                              gap: gap, phoneContextHeight: c.height,
                              narrowScopeWidth: ((Self.minContentSize.width - 2 * s.minX - gap) / 2).rounded(.down))
            let bar = broadcastBar.view
            bar.frame = NSRect(x: s.minX, y: s.maxY - BroadcastBarViewController.height,
                               width: s.width, height: BroadcastBarViewController.height)
            bar.autoresizingMask = [.width, .minYMargin]
            content.addSubview(bar)
        }
        if let w = window {
            w.contentMinSize = Self.minContentSize
            w.maxSize = Self.maxFrameSize
            // The green button zooms, up to the screen or maxSize.
            w.collectionBehavior.remove(.fullScreenPrimary)
            w.collectionBehavior.insert(.fullScreenNone)
            NotificationCenter.default.addObserver(self, selector: #selector(windowResized(_:)),
                                                   name: NSWindow.didResizeNotification, object: w)
        }
        apps.onSelect = { [weak self] app in self?.show(app) }
        show(.voice)
    }

    /// The main window goes away (disconnection): back to PHONE, so the
    /// digital app gives back what it changed and the next connection
    /// starts plain.
    func returnToPhone() {
        guard apps.selectedApp != .voice else { return }
        apps.select(.voice)
        show(.voice)
    }

    private func show(_ app: RadioApp) {
        let controller: PanelViewController
        switch app {
        case .voice: controller = VoiceContextViewController()
        case .cw: controller = CWContextViewController()
        case .rtty: controller = RTTYContextViewController()
        case .ft8: controller = FTxContextViewController()
        case .dsc: controller = DSCContextViewController()
        case .wefax: controller = WEFAXContextViewController()
        case .sstv: controller = SSTVContextViewController()
        case .navtex: controller = NAVTEXContextViewController()
        default: return   // other apps not available yet
        }
        context?.panelWillClose()
        context?.scopePanel?.panelWillClose()
        context?.view.removeFromSuperview()
        context?.scopePanel?.view.removeFromSuperview()
        footer.showTXBar(txBar(for: app, panel: controller))
        currentApp = app
        broadcastBar.view.isHidden = !app.hasBroadcastBar
        if !app.hasBroadcastBar { broadcastBar.stop() }
        layOut()
        AppModel.shared.app = app
        AppModel.shared.isFixedFrequencyApp = app.isFixedFrequency
        AppModel.shared.isDigitalApp = app.isDigital
        // Keyboard modes use the station identity in their macros: read it
        // again, it may have been changed on the radio since connecting.
        if app.isDigital { AppModel.shared.radio.readStation() }
        context = controller
        embed(controller, in: contextContainer)
        // The scope, or what the app shows in its place.
        if let replacement = controller.scopePanel {
            scope.view.removeFromSuperview()
            embed(replacement, in: scopeContainer)
        } else if scope.view.superview == nil {
            embed(scope, in: scopeContainer)
        }
        if app.hasNarrowScope { alignScope(to: controller.scopeGuide, column: controller.scopeColumnGuide) }
    }

    /// Narrow scope: the same top and bottom as a view of the context panel
    /// (laid out already: its container has its size); with `column`, also
    /// its left edge and width.
    private func alignScope(to guide: NSView?, column: NSView? = nil) {
        guard let guide, let scope = scopeContainer, let parent = scope.superview else { return }
        guide.superview?.layoutSubtreeIfNeeded()
        let g = guide.convert(guide.bounds, to: parent)
        guard g.height > 20 else { return }
        var f = NSRect(x: scope.frame.minX, y: g.minY, width: scope.frame.width, height: g.height)
        if let column {
            let c = column.convert(column.bounds, to: parent)
            if c.width > 20 { f.origin.x = c.minX; f.size.width = c.width }
        }
        scope.frame = f
    }

    /// Live resize: everything placed in code is placed again.
    @objc private func windowResized(_ note: Notification) {
        layOut()
        apps.sizeSegments()
        if currentApp.hasNarrowScope { alignScope(to: context?.scopeGuide, column: context?.scopeColumnGuide) }
    }

    /// The app's TX bar for the footer (nil: the app does not transmit yet).
    private func txBar(for app: RadioApp, panel: PanelViewController) -> PanelViewController? {
        switch app {
        case .voice: return PhoneTXBarViewController()
        case .rtty: return (panel as? RTTYContextViewController).map { RTTYTXBarViewController(panel: $0) }
        case .ft8: return (panel as? FTxContextViewController).map { FTxTXBarViewController(panel: $0) }
        case .wefax: return (panel as? WEFAXContextViewController).map { WEFAXFooterBarViewController(panel: $0) }
        case .sstv: return (panel as? SSTVContextViewController).map { SSTVTXBarViewController(panel: $0) }
        default: return nil
        }
    }

    /// Scope, context panel and broadcast strip for `currentApp` in the
    /// window's current size (see the type's comment).
    private func layOut() {
        guard let m = metrics, let content = window?.contentView else { return }
        let app = currentApp
        let b = content.bounds
        let width = b.width - 2 * m.side
        let top = b.height - m.scopeTopInset
        let barHeight = BroadcastBarViewController.height
        broadcastBar.view.frame = NSRect(x: m.side, y: top - barHeight, width: width, height: barHeight)
        guard app.isDigital else {
            let context = NSRect(x: m.side, y: m.contextBottom, width: width, height: m.phoneContextHeight)
            let scopeBottom = context.maxY + m.gap
            let scopeTop = app.hasBroadcastBar ? top - barHeight : top
            contextContainer?.frame = context
            scopeContainer?.frame = NSRect(x: m.side, y: scopeBottom, width: width, height: scopeTop - scopeBottom)
            return
        }
        let h = Self.digitalScopeHeight
        if app.hasNarrowScope {
            let w = app == .sstv ? ((width - m.gap) / 2).rounded(.down) : m.narrowScopeWidth
            contextContainer?.frame = NSRect(x: m.side, y: m.contextBottom, width: width, height: top - m.contextBottom)
            scopeContainer?.frame = NSRect(x: m.side, y: top - h, width: w, height: h)
            // The scope over the context panel's empty corner.
            if let scope = scopeContainer, let context = contextContainer, let parent = scope.superview,
               let si = parent.subviews.firstIndex(of: scope), let ci = parent.subviews.firstIndex(of: context),
               si < ci {
                parent.addSubview(scope, positioned: .above, relativeTo: context)
            }
            return
        }
        scopeContainer?.frame = NSRect(x: m.side, y: top - h, width: width, height: h)
        let contextTop = top - h - m.gap
        contextContainer?.frame = NSRect(x: m.side, y: m.contextBottom, width: width, height: contextTop - m.contextBottom)
    }

    private func embed(_ controller: NSViewController, in container: NSView?) {
        guard let container else { return }
        let v = controller.view
        v.frame = container.bounds
        v.autoresizingMask = [.width, .height]
        container.addSubview(v)
    }

    /// Radio menu › Connect / Disconnect (⌘K): from the main window it
    /// disconnects, and the app goes back to the connect window.
    @IBAction func toggleConnection(_ sender: Any?) {
        AppModel.shared.disconnect()
    }
}
