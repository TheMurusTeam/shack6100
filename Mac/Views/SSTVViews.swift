import AppKit
import ImageIO
import ShackCore
import X6100Kit

/// The RX canvas: the picture coming in (or the last one), scaled to fit,
/// its pixels kept sharp. In a split (a new VIS over the picture coming in,
/// Auto RX), as on the radio: NEW PIC fills the canvas, OLD PIC goes on in a
/// small box over its top left corner (title, progress), each with a button
/// to drop it (`onDiscardOld`, `onDiscardNew`).
/// The RX canvas. A picture already saved can be dragged (to the TX canvas
/// for a quick replay, to the Finder, to other apps).
final class SSTVCanvasView: NSView, NSDraggingSource {
    var picture: SSTVPicture? { didSet { needsDisplay = true } }
    /// Set while a split is on.
    var oldPicture: SSTVPicture? { didSet { needsDisplay = true } }
    /// Placeholder text when there is no picture.
    var emptyText = "" { didSet { needsDisplay = true } }
    var onDiscardOld: (() -> Void)?
    var onDiscardNew: (() -> Void)?

    /// OLD PIC's box: this part of the canvas's width (the radio: 200 of 800).
    static let oldBoxShare: CGFloat = 0.36

    private var discardOldRect: NSRect?
    private var discardNewRect: NSRect?
    private var pictureRect: NSRect?
    private var oldPictureRect: NSRect?
    private var down: (event: NSEvent, picture: SSTVPicture)?

    override var isFlipped: Bool { false }

    func refresh() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        discardOldRect = nil
        discardNewRect = nil
        pictureRect = nil
        oldPictureRect = nil
        if let picture {
            let r = draw(picture, in: bounds)
            pictureRect = r
            if picture.showsQuality { drawQuality(picture.quality, in: r, compact: false) }
        } else if !emptyText.isEmpty {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]
            let s = emptyText as NSString
            let size = s.size(withAttributes: a)
            s.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: a)
        }
        guard let old = oldPicture else { return }
        // NEW PIC's button, top right.
        discardNewRect = button("Discard New", right: bounds.maxX - 8, top: bounds.maxY - 8)
        // OLD PIC's box, top left: title and progress over the picture.
        let w = (bounds.width * Self.oldBoxShare).rounded()
        let ratio = old.height > 0 ? CGFloat(old.height) / CGFloat(max(old.width, 1)) : 0.75
        let header: CGFloat = 20
        // 20 pt below the top, so its title stays clear of the status text over the canvas
        let top = bounds.maxY - 28
        let box = NSRect(x: 8, y: top - header - w * ratio - 4, width: w + 4, height: w * ratio + header + 4)
        NSColor(calibratedWhite: 0.1, alpha: 0.92).setFill()
        let shape = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        shape.fill()
        NSColor(calibratedWhite: 0.63, alpha: 1).setStroke()
        shape.lineWidth = 1.5
        shape.stroke()
        let oldRect = draw(old, in: NSRect(x: box.minX + 2, y: box.minY + 2, width: w, height: w * ratio))
        oldPictureRect = oldRect
        if old.showsQuality { drawQuality(old.quality, in: oldRect, compact: true) }
        let title = "OLD – \(old.mode.name)" + (old.isFinal ? "" : "  \(Int(old.progress * 100))%")
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white]
        (title as NSString).draw(at: NSPoint(x: box.minX + 6, y: box.maxY - 16), withAttributes: a)
        // progress under the title
        let bar = NSRect(x: box.minX + 6, y: box.maxY - header + 1, width: box.width - 12, height: 2)
        NSColor(calibratedWhite: 0.3, alpha: 1).setFill()
        bar.fill()
        NSColor.systemGreen.setFill()
        NSRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(min(max(old.progress, 0), 1)), height: bar.height).fill()
        discardOldRect = button("Discard Old", right: box.maxX + 4 + NSView.measure("Discard Old") + 16, top: box.maxY)
    }

    @discardableResult
    private func draw(_ p: SSTVPicture, in area: NSRect) -> NSRect {
        guard p.width > 0, p.height > 0 else { return area }
        // The picture's own proportions (Robot 36: 320 × 240 shown 4:3).
        let scale = min(area.width / CGFloat(p.width), area.height / CGFloat(p.height))
        let size = NSSize(width: CGFloat(p.width) * scale, height: CGFloat(p.height) * scale)
        let rect = NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        if let cg = p.cgImage, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: rect)
        }
        return rect
    }

    /// The radio's quality bars at the bottom of a picture: a segment per
    /// 16 rows under its rows (green ≥ 70, yellow ≥ 30, red), the violet
    /// mean and "Avg. quality N%" from the second band on.
    private func drawQuality(_ q: SSTVQuality, in pic: NSRect, compact: Bool) {
        let nb = q.bandCount
        guard nb > 0, pic.width > 40 else { return }
        let barH: CGFloat = compact ? 4 : 8, gap: CGFloat = compact ? 2 : 4, pad: CGFloat = compact ? 4 : 8
        let font = NSFont.systemFont(ofSize: compact ? 9 : 12, weight: .semibold)
        let textH = ceil(font.ascender - font.descender)
        let width = compact ? pic.width - 8 : min(pic.width * 0.6, 340)
        let panel = NSRect(x: pic.midX - width / 2, y: pic.minY + (compact ? 4 : 10),
                           width: width, height: pad * 2 + barH * 2 + gap * 2 + textH)
        NSColor(calibratedWhite: 0, alpha: 0.6).setFill()
        NSBezierPath(roundedRect: panel, xRadius: compact ? 4 : 8, yRadius: compact ? 4 : 8).fill()
        let track = NSColor(calibratedWhite: 1, alpha: 0.18)
        let bw = panel.width - pad * 2
        // segments, top
        let seg = NSRect(x: panel.minX + pad, y: panel.maxY - pad - barH, width: bw, height: barH)
        NSGraphicsContext.saveGraphicsState()
        let segClip = NSBezierPath(roundedRect: seg, xRadius: barH / 2, yRadius: barH / 2)
        segClip.addClip()
        track.setFill()
        seg.fill()
        for (i, v) in q.bands.enumerated() {
            let x0 = (bw * CGFloat(i) / CGFloat(nb)).rounded(), x1 = (bw * CGFloat(i + 1) / CGFloat(nb)).rounded()
            switch SSTVQuality.level(v) {
            case .good: NSColor(srgbRed: 0x3C / 255.0, green: 0xBE / 255.0, blue: 0x50 / 255.0, alpha: 1).setFill()
            case .fair: NSColor(srgbRed: 0xE6 / 255.0, green: 0xBE / 255.0, blue: 0x28 / 255.0, alpha: 1).setFill()
            case .poor: NSColor(srgbRed: 0xDC / 255.0, green: 0x3C / 255.0, blue: 0x3C / 255.0, alpha: 1).setFill()
            }
            NSRect(x: seg.minX + x0, y: seg.minY, width: x1 - x0, height: barH).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        // the mean, under it
        let mean = NSRect(x: seg.minX, y: seg.minY - gap - barH, width: bw, height: barH)
        track.setFill()
        NSBezierPath(roundedRect: mean, xRadius: barH / 2, yRadius: barH / 2).fill()
        let m = q.mean
        if let m, m > 0 {
            NSColor(srgbRed: 0x96 / 255.0, green: 0x50 / 255.0, blue: 0xC8 / 255.0, alpha: 1).setFill()
            let r = NSRect(x: mean.minX, y: mean.minY, width: max(barH, bw * CGFloat(min(m, 100)) / 100), height: barH)
            NSBezierPath(roundedRect: r, xRadius: barH / 2, yRadius: barH / 2).fill()
        }
        let text = (m.map { "Avg. quality \($0)%" } ?? "Quality…") as NSString
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let tw = text.size(withAttributes: a).width
        text.draw(at: NSPoint(x: panel.midX - tw / 2, y: panel.minY + pad - 1), withAttributes: a)
    }

    /// A small button drawn over the picture; its rectangle, for clicks.
    private func button(_ title: String, right: CGFloat, top: CGFloat) -> NSRect {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let tw = NSView.measure(title)
        let r = NSRect(x: right - tw - 16, y: top - 20, width: tw + 16, height: 20)
        NSColor(calibratedRed: 0.75, green: 0.18, blue: 0.18, alpha: 0.9).setFill()
        NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
        (title as NSString).draw(at: NSPoint(x: r.minX + 8, y: r.minY + 3), withAttributes: a)
        return r
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let r = discardOldRect, r.contains(p) { onDiscardOld?(); return }
        if let r = discardNewRect, r.contains(p) { onDiscardNew?(); return }
        // the picture under the mouse: OLD's box is over NEW
        if let old = oldPicture, let r = oldPictureRect, r.contains(p) {
            down = (event, old)
        } else if let pic = picture, let r = pictureRect, r.contains(p) {
            down = (event, pic)
        } else {
            down = nil
        }
        if down == nil { super.mouseDown(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = down else { return }
        let a = d.event.locationInWindow, b = event.locationInWindow
        guard hypot(a.x - b.x, a.y - b.y) > 4 else { return }
        down = nil
        guard let url = d.picture.savedURL, FileManager.default.fileExists(atPath: url.path) else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let start = convert(a, from: nil)
        let size = NSSize(width: 96, height: 96 * CGFloat(d.picture.height) / CGFloat(max(d.picture.width, 1)))
        let image = d.picture.cgImage.map { NSImage(cgImage: $0, size: size) }
        item.setDraggingFrame(NSRect(x: start.x - size.width / 2, y: start.y - size.height / 2,
                                     width: size.width, height: size.height), contents: image)
        beginDraggingSession(with: [item], event: d.event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        down = nil
        super.mouseUp(with: event)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    override func resetCursorRects() {
        for r in [discardOldRect, discardNewRect].compactMap({ $0 }) { addCursorRect(r, cursor: .pointingHand) }
    }
}

private extension NSView {
    static func measure(_ s: String) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width)
    }
}

/// A thumbnail of the browser: double-click opens it in Preview; it can
/// be dragged (to the TX editor, to the Finder, to other apps).
final class SSTVThumbView: NSImageView, NSDraggingSource {
    let url: URL
    private var downEvent: NSEvent?

    init(url: URL, size: NSSize) {
        self.url = url
        super.init(frame: NSRect(origin: .zero, size: size))
        imageScaling = .scaleProportionallyUpOrDown
        imageFrameStyle = .none
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        toolTip = url.lastPathComponent
        unregisterDraggedTypes()     // drops go to the strip, not the image view
        isEditable = false
        image = SSTVThumbView.thumbnail(url, size: size)
    }

    required init?(coder: NSCoder) {
        fatalError("Made in code")
    }

    private static let cache = NSCache<NSURL, NSImage>()

    static func thumbnail(_ url: URL, size: NSSize) -> NSImage? {
        if let i = cache.object(forKey: url as NSURL) { return i }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: Int(max(size.width, size.height) * 2)]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: .zero)
        cache.setObject(img, forKey: url as NSURL)
        return img
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            NSWorkspace.shared.open(url)
            return
        }
        downEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = downEvent else { return }
        let a = down.locationInWindow, b = event.locationInWindow
        guard hypot(a.x - b.x, a.y - b.y) > 3 else { return }
        downEvent = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: down, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Open", action: #selector(openIt), keyEquivalent: "").target = self
        m.addItem(withTitle: "Show in Finder", action: #selector(reveal), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Move to Trash", action: #selector(trash), keyEquivalent: "").target = self
        return m
    }

    @objc private func openIt() { NSWorkspace.shared.open(url) }

    /// To the Trash (it can be put back from there); the browser reloads.
    /// An ML-denoised picture (NAME_dn.png) goes with its original.
    @objc private func trash() {
        let url = self.url
        var urls = [url]
        let base = url.deletingPathExtension().lastPathComponent
        if base.hasSuffix("_dn") {
            let original = url.deletingLastPathComponent()
                .appendingPathComponent(String(base.dropLast(3))).appendingPathExtension(url.pathExtension)
            if FileManager.default.fileExists(atPath: original.path) { urls.append(original) }
        }
        NSWorkspace.shared.recycle(urls) { _, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let error {
                        NSAlert(error: error).runModal()
                        return
                    }
                    SSTVThumbView.cache.removeObject(forKey: url as NSURL)
                    NotificationCenter.default.post(name: SSTVStorage.changed, object: nil)
                }
            }
        }
    }
    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}

/// One row of the browser: a title and a horizontal, scrolling strip of
/// thumbnails. The TX strip takes pictures dropped from the Finder.
final class SSTVStripView: NSView {
    let titleLabel = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let content = FlippedView()
    var acceptsDrops = false {
        didSet { if acceptsDrops { registerForDraggedTypes([.fileURL]) } else { unregisterDraggedTypes() } }
    }
    var onDrop: (([URL]) -> Void)?

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        titleLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        addSubview(titleLabel)
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.horizontalScrollElasticity = .allowed
        scroll.documentView = content
        addSubview(scroll)
    }

    required init?(coder: NSCoder) {
        fatalError("Made in code")
    }

    /// Resized (the window): lay out again.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        titleLabel.frame = NSRect(x: 4, y: bounds.height - 14, width: bounds.width - 8, height: 13)
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 15)
        layOutThumbs()
    }

    private var urls: [URL] = []

    func show(_ urls: [URL]) {
        guard urls != self.urls else { return }
        self.urls = urls
        content.subviews.forEach { $0.removeFromSuperview() }
        let size = thumbSize
        for u in urls { content.addSubview(SSTVThumbView(url: u, size: size)) }
        layOutThumbs()
    }

    private var thumbSize: NSSize {
        let h = max(scroll.frame.height - 4, 30)
        return NSSize(width: (h * 1.25).rounded(), height: h)
    }

    private func layOutThumbs() {
        let size = thumbSize
        var x: CGFloat = 4
        for v in content.subviews {
            v.frame = NSRect(x: x, y: 2, width: size.width, height: size.height)
            x += size.width + 4
        }
        content.frame = NSRect(x: 0, y: 0, width: max(x, scroll.contentSize.width), height: scroll.contentSize.height)
    }

    // MARK: Drops from the Finder

    private func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Not its own thumbnails.
        if let src = sender.draggingSource as? NSView, src.isDescendant(of: self) { return [] }
        return droppedURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedURLs(sender)
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}

/// The browser: recent received pictures above, pictures for TX below.
final class SSTVBrowserView: NSView {
    let received = SSTVStripView()
    let tx = SSTVStripView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        received.titleLabel.stringValue = "RECEIVED"
        tx.titleLabel.stringValue = "TX PICTURES – drop pictures here"
        tx.acceptsDrops = true
        tx.onDrop = { SSTVStorage.addToTX($0) }
        addSubview(received)
        addSubview(tx)
    }

    required init?(coder: NSCoder) {
        fatalError("Made in code")
    }

    /// Resized (the window): lay out again.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = (bounds.height - 4) / 2
        received.frame = NSRect(x: 0, y: h + 4, width: bounds.width, height: h)
        tx.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
    }

    func reload() {
        SSTVStorage.prepareTXFolder()
        received.show(SSTVStorage.pictures(in: SSTVStorage.receivedFolder, limit: 60))
        tx.show(SSTVStorage.pictures(in: SSTVStorage.txFolder))
    }
}
