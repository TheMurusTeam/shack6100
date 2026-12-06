import AppKit
import X6100Kit

/// The fax being received: rows of 1809 pixels, as the decoder gives them,
/// kept unchanged; shown with Align (pixels, sideways) and Tilt (the
/// radio's unit, see WEFAX.tiltShift) applied, scaled to the view's width.
/// Normal zoom: like paper coming out of a fax machine, the newest row at
/// the bottom, following it unless scrolled up to look at older rows.
/// Full: the whole fax in the view.
@MainActor
final class FaxView {
    /// What is kept: the rows and the number of rows dropped before them
    /// (Tilt is counted from the first row of the fax).
    struct Saved {
        fileprivate var rows: [[UInt8]]
        fileprivate var dropped: Int
    }

    static let maxRows = Int(4000)

    let scrollView = NSScrollView()
    private let page = PageView()
    private var rows: [[UInt8]] = []
    private var dropped = 0
    /// Rows with Align and Tilt applied, one after the other.
    private var shown = Data()

    enum Zoom: Int { case normal, full }

    var zoom = Zoom.normal { didSet { if zoom != oldValue { layOut(follow: true) } } }
    var align = 0 { didSet { if align != oldValue { renderAll() } } }
    var tilt = 0 { didSet { if tilt != oldValue { renderAll() } } }
    var rowCount: Int { rows.count }

    /// A picture of the fax, the same size (WEFAX Post Proc.: the cleaned
    /// fax), shown instead of it while showsOverlay. Dropped when the fax
    /// changes (rows, Align, Tilt, Clear), and then onOverlayDropped is
    /// called.
    var overlay: CGImage? { didSet { update(follow: false) } }
    var showsOverlay = true { didSet { if showsOverlay != oldValue { update(follow: false) } } }
    var onOverlayDropped: (() -> Void)?

    private func dropOverlay() {
        guard overlay != nil else { return }
        overlay = nil
        onOverlayDropped?()
    }

    /// The fax as shown (Align and Tilt applied), one byte a pixel, row
    /// after row, WEFAX.width wide.
    var pixels: [UInt8] { [UInt8](shown) }

    /// Builds the view inside `container`, filling it.
    func install(in container: NSView, inset: CGFloat = 4) {
        scrollView.frame = container.bounds.insetBy(dx: inset, dy: inset)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .black
        scrollView.borderType = .noBorder
        scrollView.appearance = NSAppearance(named: .darkAqua)
        page.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        page.autoresizingMask = [.width]
        scrollView.documentView = page
        container.addSubview(scrollView)
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                               object: scrollView.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layOut(follow: true) }
        }
        layOut(follow: true)
    }

    var saved: Saved { Saved(rows: rows, dropped: dropped) }

    func restore(_ s: Saved) {
        rows = s.rows
        dropped = s.dropped
        renderAll()
    }

    func clear() {
        dropOverlay()
        rows = []
        dropped = 0
        shown = Data()
        update(follow: true)
    }

    func add(_ new: [[UInt8]]) {
        if !new.isEmpty { dropOverlay() }
        let follow = isAtBottom
        for r in new where r.count == WEFAX.width {
            rows.append(r)
            appendShown(r, index: dropped + rows.count - 1)
        }
        if rows.count > Self.maxRows {
            let n = rows.count - Self.maxRows
            rows.removeFirst(n)
            dropped += n
            shown.removeFirst(n * WEFAX.width)
        }
        update(follow: follow)
    }

    // MARK: Rendering

    private func appendShown(_ r: [UInt8], index: Int) {
        let w = WEFAX.width
        let shift = align + WEFAX.tiltShift(row: index, tilt: tilt)
        var out = [UInt8](repeating: 0, count: w)
        // out[x] = r[x - shift], around the line.
        var s = (-shift) % w
        if s < 0 { s += w }
        r.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for x in 0 ..< w {
                    dst[x] = src[s]
                    s += 1
                    if s == w { s = 0 }
                }
            }
        }
        shown.append(contentsOf: out)
    }

    private func renderAll() {
        dropOverlay()
        shown = Data()
        shown.reserveCapacity(rows.count * WEFAX.width)
        for (i, r) in rows.enumerated() { appendShown(r, index: dropped + i) }
        update(follow: isAtBottom)
    }

    private func update(follow: Bool) {
        page.image = (showsOverlay ? overlay : nil) ?? Self.image(shown, rows: rows.count)
        layOut(follow: follow)
    }

    /// The fax as shown (Align and Tilt applied), for saving.
    var image: CGImage? { Self.image(shown, rows: rows.count) }

    private static func image(_ data: Data, rows: Int) -> CGImage? {
        guard rows > 0, let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: WEFAX.width, height: rows, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: WEFAX.width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Layout

    private var isAtBottom: Bool {
        let clip = scrollView.contentView.bounds
        return clip.maxY >= page.frame.height - 4
    }

    /// Normal: the page as tall as the picture (at the view's width), at
    /// least as tall as the view; the picture at its bottom. Full: the page
    /// is the view, the picture fits in it, centred.
    private func layOut(follow: Bool) {
        let view = scrollView.contentSize
        let n = CGFloat(rows.count)
        let w = CGFloat(WEFAX.width)
        switch zoom {
        case .full:
            let scale = n > 0 ? min(view.width / w, view.height / n) : 0
            let size = NSSize(width: (w * scale).rounded(), height: (n * scale).rounded())
            page.picture = NSRect(x: ((view.width - size.width) / 2).rounded(),
                                  y: ((view.height - size.height) / 2).rounded(),
                                  width: size.width, height: size.height)
            page.frame = NSRect(origin: .zero, size: view)
            page.needsDisplay = true
            page.scroll(.zero)
        case .normal:
            let pictureHeight = (n * view.width / w).rounded()
            let height = max(pictureHeight, view.height)
            page.picture = NSRect(x: 0, y: height - pictureHeight, width: view.width, height: pictureHeight)
            page.frame = NSRect(x: 0, y: 0, width: view.width, height: height)
            page.needsDisplay = true
            if follow {
                page.scroll(NSPoint(x: 0, y: max(0, height - view.height)))
            }
        }
    }

    /// Draws the picture at the bottom of the page.
    private final class PageView: NSView {
        var image: CGImage?
        /// Where the picture goes (flipped coordinates).
        var picture = NSRect.zero

        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.setFill()
            dirtyRect.fill()
            guard let image, picture.height > 0 else { return }
            let rect = picture
            NSGraphicsContext.current?.imageInterpolation = .high
            NSImage(cgImage: image, size: rect.size).draw(in: rect, from: .zero, operation: .copy, fraction: 1,
                                                          respectFlipped: true, hints: nil)
        }
    }
}
