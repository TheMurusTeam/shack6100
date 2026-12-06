import UIKit
import ImageIO
import QuickLook
import ShackCore
import X6100Kit

/// The RX canvas: the picture coming in (or the last one), scaled to fit.
/// In a split (a new VIS over the picture coming in, Auto RX), as on the
/// radio: NEW PIC fills the canvas, OLD PIC goes on in a small box over its
/// top left corner (title, progress), each with a button to drop it
/// (`onDiscardOld`, `onDiscardNew`). A picture already saved can be dragged
/// (to the TX canvas for a quick replay, to other apps).
@MainActor
final class SSTVCanvasView: UIView, UIDragInteractionDelegate, UIGestureRecognizerDelegate {
    var picture: SSTVPicture? { didSet { setNeedsDisplay() } }
    /// Set while a split is on.
    var oldPicture: SSTVPicture? { didSet { setNeedsDisplay() } }
    /// Placeholder text when there is no picture.
    var emptyText = "" { didSet { setNeedsDisplay() } }
    var onDiscardOld: (() -> Void)?
    var onDiscardNew: (() -> Void)?
    /// A saved picture dragged at once (a move right away; touch and hold
    /// gives the system drag, to other apps).
    var onQuickDrag: ((SSTVQuickDrag) -> Void)?
    private let quickPan = UIPanGestureRecognizer()
    private var quickPicture: SSTVPicture?
    private var touchTime: TimeInterval = 0

    /// OLD PIC's box: this part of the canvas's width (the radio: 200 of 800).
    static let oldBoxShare: CGFloat = 0.36

    private var discardOldRect: CGRect?
    private var discardNewRect: CGRect?
    private var pictureRect: CGRect?
    private var oldPictureRect: CGRect?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        backgroundColor = .black
        contentMode = .redraw
        isOpaque = true
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        addInteraction(UIDragInteraction(delegate: self))
        quickPan.addTarget(self, action: #selector(quickPanned(_:)))
        quickPan.maximumNumberOfTouches = 1
        quickPan.delegate = self
        addGestureRecognizer(quickPan)
    }

    // MARK: Quick drag

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if g === quickPan { touchTime = touch.timestamp }
        return true
    }

    // UIView's own (the delegate's method has the same name): for quickPan.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === quickPan else { return super.gestureRecognizerShouldBegin(g) }
        guard ProcessInfo.processInfo.systemUptime - touchTime < 0.4,
              let pic = savedPicture(at: quickPan.location(in: self)), let url = pic.savedURL,
              FileManager.default.fileExists(atPath: url.path) else { return false }
        quickPicture = pic
        return true
    }

    @objc private func quickPanned(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: nil)
        switch g.state {
        case .began:
            if let pic = quickPicture, let url = pic.savedURL {
                onQuickDrag?(.began(url, pic.cgImage.map { UIImage(cgImage: $0) }, p))
            }
        case .changed: onQuickDrag?(.moved(p))
        case .ended: onQuickDrag?(.ended(p))
        default: onQuickDrag?(.cancelled)
        }
    }

    func refresh() { setNeedsDisplay() }

    override func draw(_ rect: CGRect) {
        UIColor.black.setFill()
        UIRectFill(bounds)
        discardOldRect = nil
        discardNewRect = nil
        pictureRect = nil
        oldPictureRect = nil
        if let picture {
            let r = draw(picture, in: bounds)
            pictureRect = r
            if picture.showsQuality { drawQuality(picture.quality, in: r, compact: false) }
        } else if !emptyText.isEmpty {
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.secondaryLabel]
            let s = emptyText as NSString
            let size = s.size(withAttributes: a)
            s.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: a)
        }
        guard let old = oldPicture else { return }
        // NEW PIC's button, top right.
        discardNewRect = button("Discard New", right: bounds.maxX - 8, top: bounds.minY + 8)
        // OLD PIC's box, top left (28 pt down: clear of the status text).
        let w = (bounds.width * Self.oldBoxShare).rounded()
        let ratio = old.height > 0 ? CGFloat(old.height) / CGFloat(max(old.width, 1)) : 0.75
        let header: CGFloat = 22
        let box = CGRect(x: 8, y: bounds.minY + 34, width: w + 4, height: w * ratio + header + 4)
        let shape = UIBezierPath(roundedRect: box, cornerRadius: 6)
        UIColor(white: 0.1, alpha: 0.92).setFill()
        shape.fill()
        UIColor(white: 0.63, alpha: 1).setStroke()
        shape.lineWidth = 1.5
        shape.stroke()
        let oldRect = draw(old, in: CGRect(x: box.minX + 2, y: box.minY + header + 2, width: w, height: w * ratio))
        oldPictureRect = oldRect
        if old.showsQuality { drawQuality(old.quality, in: oldRect, compact: true) }
        let title = "OLD – \(old.mode.name)" + (old.isFinal ? "" : "  \(Int(old.progress * 100))%")
        let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: UIColor.white]
        (title as NSString).draw(at: CGPoint(x: box.minX + 6, y: box.minY + 3), withAttributes: a)
        // progress under the title
        let bar = CGRect(x: box.minX + 6, y: box.minY + header - 3, width: box.width - 12, height: 2)
        UIColor(white: 0.3, alpha: 1).setFill()
        UIRectFill(bar)
        UIColor.systemGreen.setFill()
        UIRectFill(CGRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(min(max(old.progress, 0), 1)), height: bar.height))
        discardOldRect = button("Discard Old", right: box.maxX + 8 + Self.measure("Discard Old") + 20, top: box.minY)
    }

    @discardableResult
    private func draw(_ p: SSTVPicture, in area: CGRect) -> CGRect {
        guard p.width > 0, p.height > 0 else { return area }
        // The picture's own proportions (Robot 36: 320 × 240 shown 4:3).
        let scale = min(area.width / CGFloat(p.width), area.height / CGFloat(p.height))
        let size = CGSize(width: CGFloat(p.width) * scale, height: CGFloat(p.height) * scale)
        let rect = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        if let cg = p.cgImage, let ctx = UIGraphicsGetCurrentContext() {
            ctx.interpolationQuality = .medium
            UIImage(cgImage: cg).draw(in: rect)
        }
        return rect
    }

    /// The radio's quality bars at the bottom of a picture: a segment per
    /// 16 rows under its rows (green ≥ 70, yellow ≥ 30, red), the violet
    /// mean and "Avg. quality N%" from the second band on.
    private func drawQuality(_ q: SSTVQuality, in pic: CGRect, compact: Bool) {
        let nb = q.bandCount
        guard nb > 0, pic.width > 40 else { return }
        let barH: CGFloat = compact ? 4 : 8, gap: CGFloat = compact ? 2 : 4, pad: CGFloat = compact ? 4 : 8
        let font = UIFont.systemFont(ofSize: compact ? 9 : 13, weight: .semibold)
        let textH = ceil(font.lineHeight)
        let width = compact ? pic.width - 8 : min(pic.width * 0.6, 340)
        let height = pad * 2 + barH * 2 + gap * 2 + textH
        let panel = CGRect(x: pic.midX - width / 2, y: pic.maxY - (compact ? 4 : 10) - height, width: width, height: height)
        UIColor(white: 0, alpha: 0.6).setFill()
        UIBezierPath(roundedRect: panel, cornerRadius: compact ? 4 : 8).fill()
        let track = UIColor(white: 1, alpha: 0.18)
        let bw = panel.width - pad * 2
        // segments, top
        let seg = CGRect(x: panel.minX + pad, y: panel.minY + pad, width: bw, height: barH)
        let ctx = UIGraphicsGetCurrentContext()
        ctx?.saveGState()
        UIBezierPath(roundedRect: seg, cornerRadius: barH / 2).addClip()
        track.setFill()
        UIRectFill(seg)
        for (i, v) in q.bands.enumerated() {
            let x0 = (bw * CGFloat(i) / CGFloat(nb)).rounded(), x1 = (bw * CGFloat(i + 1) / CGFloat(nb)).rounded()
            switch SSTVQuality.level(v) {
            case .good: UIColor(red: 0x3C / 255.0, green: 0xBE / 255.0, blue: 0x50 / 255.0, alpha: 1).setFill()
            case .fair: UIColor(red: 0xE6 / 255.0, green: 0xBE / 255.0, blue: 0x28 / 255.0, alpha: 1).setFill()
            case .poor: UIColor(red: 0xDC / 255.0, green: 0x3C / 255.0, blue: 0x3C / 255.0, alpha: 1).setFill()
            }
            UIRectFill(CGRect(x: seg.minX + x0, y: seg.minY, width: x1 - x0, height: barH))
        }
        ctx?.restoreGState()
        // the mean, under it
        let mean = CGRect(x: seg.minX, y: seg.maxY + gap, width: bw, height: barH)
        track.setFill()
        UIBezierPath(roundedRect: mean, cornerRadius: barH / 2).fill()
        let m = q.mean
        if let m, m > 0 {
            UIColor(red: 0x96 / 255.0, green: 0x50 / 255.0, blue: 0xC8 / 255.0, alpha: 1).setFill()
            let r = CGRect(x: mean.minX, y: mean.minY, width: max(barH, bw * CGFloat(min(m, 100)) / 100), height: barH)
            UIBezierPath(roundedRect: r, cornerRadius: barH / 2).fill()
        }
        let text = (m.map { "Avg. quality \($0)%" } ?? "Quality…") as NSString
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        let tw = text.size(withAttributes: a).width
        text.draw(at: CGPoint(x: panel.midX - tw / 2, y: mean.maxY + gap), withAttributes: a)
    }

    private static func measure(_ s: String) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 13, weight: .medium)]).width)
    }

    /// A small button drawn over the picture; its rectangle, for taps.
    private func button(_ title: String, right: CGFloat, top: CGFloat) -> CGRect {
        let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: UIColor.white]
        let tw = Self.measure(title)
        let r = CGRect(x: right - tw - 20, y: top, width: tw + 20, height: 26)
        UIColor(red: 0.75, green: 0.18, blue: 0.18, alpha: 0.9).setFill()
        UIBezierPath(roundedRect: r, cornerRadius: 13).fill()
        (title as NSString).draw(at: CGPoint(x: r.minX + 10, y: r.minY + 5), withAttributes: a)
        return r
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: self)
        if let r = discardOldRect, r.insetBy(dx: -6, dy: -6).contains(p) { onDiscardOld?(); return }
        if let r = discardNewRect, r.insetBy(dx: -6, dy: -6).contains(p) { onDiscardNew?() }
    }

    // MARK: Drag

    /// The picture under the finger, if saved (OLD's box is over NEW).
    private func savedPicture(at p: CGPoint) -> SSTVPicture? {
        if let old = oldPicture, let r = oldPictureRect, r.contains(p) { return old.savedURL == nil ? nil : old }
        if let pic = picture, let r = pictureRect, r.contains(p) { return pic.savedURL == nil ? nil : pic }
        return nil
    }

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        guard let pic = savedPicture(at: session.location(in: self)), let url = pic.savedURL,
              FileManager.default.fileExists(atPath: url.path) else { return [] }
        return [SSTVDrag.item(url, image: pic.cgImage.map { UIImage(cgImage: $0) })]
    }
}

/// A picture dragged at once within the app (browser, RX canvas → TX
/// canvas), not a system drag. Points in window coordinates.
enum SSTVQuickDrag {
    case began(URL, UIImage?, CGPoint)
    case moved(CGPoint)
    case ended(CGPoint)
    case cancelled
}

/// Dragging a picture file: to the TX canvas (in the app: its URL), to
/// other apps (the PNG).
enum SSTVDrag {
    @MainActor
    static func item(_ url: URL, image: UIImage?) -> UIDragItem {
        let provider = NSItemProvider(contentsOf: url) ?? NSItemProvider()
        let item = UIDragItem(itemProvider: provider)
        item.localObject = url
        if let image {
            item.previewProvider = {
                let v = UIImageView(image: image)
                v.frame = CGRect(x: 0, y: 0, width: 120, height: 120 * image.size.height / max(image.size.width, 1))
                v.contentMode = .scaleAspectFit
                return UIDragPreview(view: v)
            }
        }
        return item
    }
}

/// Thumbnails of picture files, cached.
enum SSTVThumbnails {
    private static let cache = NSCache<NSURL, UIImage>()

    static func image(_ url: URL, maxPixels: Int) -> UIImage? {
        if let i = cache.object(forKey: url as NSURL) { return i }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = UIImage(cgImage: cg)
        cache.setObject(img, forKey: url as NSURL)
        return img
    }

    static func forget(_ url: URL) {
        cache.removeObject(forKey: url as NSURL)
    }
}

/// One row of the browser: a title and a horizontal, scrolling strip of
/// thumbnails. Tap: the picture full size (Quick Look); touch and hold: a
/// menu (`menuProvider`); drag: to the TX canvas or to other apps.
@MainActor
final class SSTVStripView: UIView, UICollectionViewDataSource, UICollectionViewDelegate,
                           UICollectionViewDragDelegate, UICollectionViewDropDelegate, UIGestureRecognizerDelegate {
    /// A thumbnail dragged at once: a move mostly up or down that starts on
    /// it right away (a sideways move scrolls the strip; touch and hold
    /// gives the menu and the system drag, to other apps).
    var onQuickDrag: ((SSTVQuickDrag) -> Void)?
    private let quickPan = UIPanGestureRecognizer()
    private var quickURL: URL?
    private var quickImage: UIImage?
    private var touchTime: TimeInterval = 0

    let titleLabel = UILabel()
    /// A button at the right of the title (TX strip: add pictures).
    let accessoryButton = UIButton(type: .system)
    private var collection: UICollectionView!
    private(set) var urls: [URL] = []
    var onOpen: ((URL) -> Void)?
    var menuProvider: ((URL) -> UIMenu?)?
    /// Pictures dropped from other apps (nil: drops not taken).
    var onDropImages: (([NSItemProvider]) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .secondaryLabel
        addSubview(titleLabel)
        accessoryButton.isHidden = true
        addSubview(accessoryButton)
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 6
        layout.sectionInset = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collection.backgroundColor = .clear
        collection.showsHorizontalScrollIndicator = false
        collection.alwaysBounceHorizontal = true
        collection.register(Cell.self, forCellWithReuseIdentifier: "thumb")
        collection.dataSource = self
        collection.delegate = self
        collection.dragDelegate = self
        collection.dropDelegate = self
        addSubview(collection)
        quickPan.addTarget(self, action: #selector(quickPanned(_:)))
        quickPan.maximumNumberOfTouches = 1
        quickPan.delegate = self
        collection.addGestureRecognizer(quickPan)
        collection.panGestureRecognizer.require(toFail: quickPan)
    }

    // MARK: Quick drag

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if g === quickPan { touchTime = touch.timestamp }
        return true
    }

    // UIView's own (the delegate's method has the same name): for quickPan.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === quickPan else { return super.gestureRecognizerShouldBegin(g) }
        let v = quickPan.velocity(in: collection)
        // Right away (not after touch and hold) and mostly up or down.
        guard abs(v.y) > abs(v.x), ProcessInfo.processInfo.systemUptime - touchTime < 0.4,
              let ip = collection.indexPathForItem(at: quickPan.location(in: collection)),
              urls.indices.contains(ip.item) else { return false }
        quickURL = urls[ip.item]
        quickImage = (collection.cellForItem(at: ip) as? Cell)?.imageView.image
        return true
    }

    @objc private func quickPanned(_ g: UIPanGestureRecognizer) {
        let p = g.location(in: nil)
        switch g.state {
        case .began:
            if let url = quickURL { onQuickDrag?(.began(url, quickImage, p)) }
        case .changed:
            onQuickDrag?(.moved(p))
        case .ended:
            onQuickDrag?(.ended(p))
        default:
            onQuickDrag?(.cancelled)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("Made in code")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        titleLabel.frame = CGRect(x: 4, y: 0, width: bounds.width - 48, height: 18)
        accessoryButton.frame = CGRect(x: bounds.width - 40, y: -6, width: 36, height: 30)
        collection.frame = CGRect(x: 0, y: 20, width: bounds.width, height: max(bounds.height - 20, 0))
        if let layout = collection.collectionViewLayout as? UICollectionViewFlowLayout {
            let h = max(collection.bounds.height - 2, 30)
            let size = CGSize(width: (h * 1.25).rounded(), height: h)
            if layout.itemSize != size { layout.itemSize = size }
        }
    }

    func show(_ urls: [URL]) {
        guard urls != self.urls else { return }
        self.urls = urls
        collection.reloadData()
    }

    // MARK: Collection

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        urls.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "thumb", for: indexPath) as! Cell
        let url = urls[indexPath.item]
        cell.url = url
        let px = Int(max(collectionView.bounds.height, 60) * 2.5)
        cell.imageView.image = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let img = SSTVThumbnails.image(url, maxPixels: px)
            DispatchQueue.main.async {
                if cell.url == url { cell.imageView.image = img }
            }
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        onOpen?(urls[indexPath.item])
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let i = indexPaths.first?.item, urls.indices.contains(i) else { return nil }
        let url = urls[i]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.menuProvider?(url)
        }
    }

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        let url = urls[indexPath.item]
        return [SSTVDrag.item(url, image: (collectionView.cellForItem(at: indexPath) as? Cell)?.imageView.image)]
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        // Pictures from other apps, not our own thumbnails.
        onDropImages != nil && session.localDragSession == nil && session.canLoadObjects(ofClass: UIImage.self)
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        UICollectionViewDropProposal(operation: session.localDragSession == nil ? .copy : .forbidden)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        onDropImages?(coordinator.items.map(\.dragItem.itemProvider))
    }

    private final class Cell: UICollectionViewCell {
        let imageView = UIImageView()
        var url: URL?

        override init(frame: CGRect) {
            super.init(frame: frame)
            imageView.frame = contentView.bounds
            imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            imageView.contentMode = .scaleAspectFit
            imageView.backgroundColor = .black
            imageView.layer.cornerRadius = 4
            imageView.clipsToBounds = true
            contentView.addSubview(imageView)
        }

        required init?(coder: NSCoder) {
            fatalError("Made in code")
        }
    }
}

/// The browser: recent received pictures above, pictures for TX below.
@MainActor
final class SSTVBrowserView: UIView {
    let received = SSTVStripView()
    let tx = SSTVStripView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        received.titleLabel.text = "RECEIVED"
        tx.titleLabel.text = "TX PICTURES – drop pictures here, or +"
        tx.accessoryButton.isHidden = false
        tx.accessoryButton.setImage(UIImage(systemName: "plus.circle"), for: .normal)
        addSubview(received)
        addSubview(tx)
    }

    required init?(coder: NSCoder) {
        fatalError("Made in code")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = (bounds.height - 8) / 2
        received.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        tx.frame = CGRect(x: 0, y: h + 8, width: bounds.width, height: h)
    }

    func reload() {
        SSTVStorage.prepareTXFolder()
        received.show(SSTVStorage.pictures(in: SSTVStorage.receivedFolder, limit: 60))
        tx.show(SSTVStorage.pictures(in: SSTVStorage.txFolder))
    }
}

/// Quick Look for one picture file.
final class SSTVPreviewSource: NSObject, QLPreviewControllerDataSource {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        url as NSURL
    }
}
