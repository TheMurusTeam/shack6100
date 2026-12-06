import AppKit
import WebKit

/// A web page in a sheet over the main window, so a link does not leave
/// the app (VesselFinder from DSC, …): back, forward, reload, the page's
/// title, "Open in Browser" and Close (Esc). Cookies and the sites'
/// consent are kept (default data store), so a banner accepted once does
/// not come back.
///
/// XIB: WebSheetController.xib (window 940 × 640, resizable)
///   - backButton, forwardButton, reloadButton: NSButton → goBack(_:),
///     goForward(_:), reload(_:)
///   - progress:      NSProgressIndicator, spinning while the page loads
///   - titleLabel:    NSTextField, the page's title
///   - Open in Browser button → openInBrowser(_:)
///   - Close button (Esc) → closeSheet(_:)
///   - webContainer:  NSView, the WKWebView fills it (made in code)
@MainActor
final class WebSheetController: NSWindowController, WKNavigationDelegate, WKUIDelegate {
    @IBOutlet weak var backButton: NSButton?
    @IBOutlet weak var forwardButton: NSButton?
    @IBOutlet weak var reloadButton: NSButton?
    @IBOutlet weak var progress: NSProgressIndicator?
    @IBOutlet weak var titleLabel: NSTextField?
    @IBOutlet weak var webContainer: NSView?

    private var webView: WKWebView?
    /// In a window of its own (QRZ.COM's tabs), not a sheet: called when
    /// it closes.
    var onClose: (() -> Void)?
    private var closeObserver: NSObjectProtocol?
    private var observations: [NSKeyValueObservation] = []
    private let firstURL: URL

    /// The sheet open now (it keeps itself alive until closed).
    private static var current: WebSheetController?

    /// Opens `url` in a sheet over `parent`; with a sheet already open, the
    /// page goes there.
    static func show(_ url: URL, over parent: NSWindow) {
        if let c = current {
            c.webView?.load(URLRequest(url: url))
            return
        }
        let c = WebSheetController(url: url)
        current = c
        guard let w = c.window else { return }
        // A little inside the main window.
        let f = parent.contentLayoutRect
        w.setContentSize(NSSize(width: min(940, f.width - 40), height: min(640, f.height - 40)))
        parent.beginSheet(w) { _ in current = nil }
    }

    init(url: URL) {
        firstURL = url
        super.init(window: nil)
    }

    required init?(coder: NSCoder) { fatalError("made in code") }

    override var windowNibName: NSNib.Name? { "WebSheetController" }

    override func windowDidLoad() {
        super.windowDidLoad()
        guard let box = webContainer else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let web = WKWebView(frame: box.bounds, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        box.addSubview(web)
        webView = web
        backButton?.toolTip = "Back"
        forwardButton?.toolTip = "Forward"
        reloadButton?.toolTip = "Reload"
        titleLabel?.stringValue = firstURL.host ?? ""
        observations = [
            web.observe(\.title) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.syncTitle(w) }
            },
            web.observe(\.isLoading) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.syncLoading(w) }
            },
            web.observe(\.canGoBack) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.backButton?.isEnabled = w.canGoBack }
            },
            web.observe(\.canGoForward) { [weak self] w, _ in
                MainActor.assumeIsolated { self?.forwardButton?.isEnabled = w.canGoForward }
            },
        ]
        backButton?.isEnabled = false
        forwardButton?.isEnabled = false
        web.load(URLRequest(url: firstURL))
    }

    private func syncTitle(_ w: WKWebView) {
        let t = w.title ?? ""
        titleLabel?.stringValue = t.isEmpty ? (w.url?.host ?? "") : t
    }

    private func syncLoading(_ w: WKWebView) {
        if w.isLoading { progress?.startAnimation(nil) } else { progress?.stopAnimation(nil) }
    }

    // MARK: Actions

    @IBAction func goBack(_ sender: Any?) { webView?.goBack() }
    @IBAction func goForward(_ sender: Any?) { webView?.goForward() }
    @IBAction func reload(_ sender: Any?) { webView?.reload() }

    @IBAction func openInBrowser(_ sender: Any?) {
        NSWorkspace.shared.open(webView?.url ?? firstURL)
    }

    /// Close: ends the sheet, or closes the window (the tab).
    @IBAction func closeSheet(_ sender: Any?) {
        webView?.stopLoading()
        guard let w = window else { return }
        if let parent = w.sheetParent {
            observations = []
            parent.endSheet(w)
        } else {
            w.close()
        }
    }

    /// Loads another page (the window kept).
    func load(_ url: URL) { webView?.load(URLRequest(url: url)) }

    /// As a window of its own: closable, and onClose when it goes.
    func makeWindow(title: String) -> NSWindow? {
        guard let w = window else { return nil }
        w.styleMask.insert([.closable, .miniaturizable])
        w.title = title
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w,
                                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.webView?.stopLoading()
                self.observations = []
                if let o = self.closeObserver { NotificationCenter.default.removeObserver(o) }
                self.onClose?()
            }
        }
        return w
    }

    // MARK: WKUIDelegate

    /// Links that would open a new window (target="_blank") open here.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    // MARK: WKNavigationDelegate

    /// Not http(s) (mailto:, app links): to the system.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if let url = navigationAction.request.url, let s = url.scheme?.lowercased(),
           !["http", "https", "about", "blob", "data"].contains(s) {
            NSWorkspace.shared.open(url)
            return .cancel
        }
        return .allow
    }
}
