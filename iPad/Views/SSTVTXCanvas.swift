import UIKit
import ShackCore
import UniformTypeIdentifiers
import X6100Kit

// MARK: Model (SSTVColor, SSTVLayer, SSTVCompositionData: ShackCore)

extension SSTVColor {
    init(_ c: UIColor) {
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(r: Double(min(max(r, 0), 1)), g: Double(min(max(g, 0), 1)), b: Double(min(max(b, 0), 1)), a: Double(a))
    }

    var ui: UIColor { UIColor(red: r, green: g, blue: b, alpha: a) }
}

/// The TX picture and its drawing (as the Mac's SSTVComposition).
@MainActor
final class SSTVComposition {
    var data = SSTVCompositionData()
    private var images: [String: UIImage] = [:]
    /// Fills in the placeholders of the texts when drawing.
    var resolve: (String) -> String = { $0 }

    var background: UIImage? { data.backgroundPath.flatMap(image) }

    /// A picture by its path (found again if the app's folder moved).
    func image(_ path: String) -> UIImage? {
        if let i = images[path] { return i }
        guard let real = SSTVStorage.locate(path), let i = UIImage(contentsOfFile: real), i.size.width > 0 else { return nil }
        images[path] = i
        return i
    }

    // MARK: Text

    func font(_ l: SSTVLayer) -> UIFont {
        UIFont(name: l.fontName, size: CGFloat(l.fontSize)) ?? .boldSystemFont(ofSize: CGFloat(l.fontSize))
    }

    func attributes(_ l: SSTVLayer, outline: Bool) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.alignment = [.left, .center, .right][min(max(l.alignment, 0), 2)]
        var a: [NSAttributedString.Key: Any] = [.font: font(l), .paragraphStyle: p, .foregroundColor: l.color.ui]
        if outline {
            // Stroke only, as wide as the outline on each side.
            a[.strokeColor] = l.outlineColor.ui
            a[.strokeWidth] = l.outlineWidth * 2 / max(l.fontSize, 1) * 100
        }
        return a
    }

    /// The size a text needs: its longest line, its lines, the outline.
    func naturalSize(_ l: SSTVLayer) -> CGSize {
        let t = resolve(l.text)
        let s = NSAttributedString(string: t.isEmpty ? " " : t, attributes: attributes(l, outline: false))
        let r = s.boundingRect(with: CGSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                               context: nil)
        return CGSize(width: ceil(r.width) + 2 + l.outlineWidth * 2, height: ceil(r.height) + l.outlineWidth * 2)
    }

    /// Texts: as wide and as tall as their content. The width changes
    /// around the text's alignment (left: its left side stays; centre: its
    /// middle; right: its right side), so texts keep their place.
    func fitTexts() {
        for i in data.layers.indices where data.layers[i].kind == .text {
            var l = data.layers[i]
            let size = naturalSize(l)
            let w = Double(size.width)
            if abs(w - l.width) > 0.5 {
                switch l.alignment {
                case 1: l.x += (l.width - w) / 2
                case 2: l.x += l.width - w
                default: break
                }
                l.width = w
            }
            l.height = Double(size.height)
            data.layers[i] = l
        }
    }

    // MARK: Drawing

    /// Draws into the current UIKit context (y down), canvas pixels.
    func draw(width: Int, height: Int, skipping skip: UUID? = nil) {
        UIColor.black.setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: width, height: height))
        UIGraphicsGetCurrentContext()?.interpolationQuality = .high
        if let bg = background {
            let iw = bg.size.width, ih = bg.size.height
            let s = max(CGFloat(width) / iw, CGFloat(height) / ih) * CGFloat(data.zoom)
            let w = iw * s, h = ih * s
            let rect = CGRect(x: CGFloat(width) / 2 + CGFloat(data.offsetX) - w / 2,
                              y: CGFloat(height) / 2 + CGFloat(data.offsetY) - h / 2, width: w, height: h)
            bg.draw(in: rect)
        }
        for l in data.layers where l.id != skip {
            switch l.kind {
            case .image:
                guard let img = image(l.path) else { continue }
                img.draw(in: l.rect)
                if l.outlineWidth > 0 {
                    l.outlineColor.ui.setStroke()
                    let b = UIBezierPath(rect: l.rect.insetBy(dx: CGFloat(l.outlineWidth) / 2, dy: CGFloat(l.outlineWidth) / 2))
                    b.lineWidth = CGFloat(l.outlineWidth)
                    b.stroke()
                }
            case .text:
                let rect = l.rect.insetBy(dx: CGFloat(l.outlineWidth), dy: CGFloat(l.outlineWidth))
                let text = resolve(l.text)
                if l.outlineWidth > 0 {
                    NSAttributedString(string: text, attributes: attributes(l, outline: true))
                        .draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                }
                NSAttributedString(string: text, attributes: attributes(l, outline: false))
                    .draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
        }
    }

    /// The canvas as RGB pixels (for the encoder) and as an image (to show).
    func render(width: Int, height: Int, skipping skip: UUID? = nil) -> (rgb: [UInt8], image: CGImage)? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        draw(width: width, height: height, skipping: skip)
        UIGraphicsPopContext()
        guard let image = ctx.makeImage(), let raw = ctx.data else { return nil }
        let p = raw.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        for i in 0 ..< width * height {
            rgb[i * 3] = p[i * 4]
            rgb[i * 3 + 1] = p[i * 4 + 1]
            rgb[i * 3 + 2] = p[i * 4 + 2]
        }
        return (rgb, image)
    }
}

// MARK: Editor

/// The TX canvas: the picture exactly as it will be sent, scaled to fit,
/// and its editor (as the Mac's SSTVTXCanvasView, with touches).
///
/// - Drop a picture (browser, RX canvas, other apps): a TX picture becomes
///   the background, replacing the one there; a received one always a
///   thumbnail where it is dropped (2026-12-11). From the browser a thumbnail
///   drags at once (`place`), without touch and hold.
/// - Tap a layer to select it, outside to deselect. While a layer is
///   selected, touches act on it only: drag (anywhere) to move it, drag a
///   corner handle to resize it (texts: the font grows with it, the box
///   follows the text), pinch to resize it. Double tap a text to edit it:
///   the text is typed in a panel above the keyboard, with the picture.
///   A layer dragged out of the picture (the part sent) turns red with a
///   bin: let go there, it is deleted (undo puts it back).
/// - With nothing selected, drag the background to move it, pinch to zoom
///   it, double tap to fit it again.
/// - Texts are as wide as their content.
/// - Touch and hold: Edit Text, Bring to Front, Send to Back, Duplicate,
///   Use as Background, Delete; on the background: Add Text Here, Paste,
///   Remove Background, Clear All.
/// - Two columns beside the picture, always kept (the picture fits between
///   them, 2026-12-11): left, the panel's editor controls (`leftControls`,
///   one above the other, centred); right, bigger and smaller (the selected
///   layer by 20%), undo, redo (`undoButton`, `redoButton`: the panel acts)
///   and trash (deletes the selected layer).
/// - Undo / redo: its own undo manager (`undoManager`).
@MainActor
final class SSTVTXCanvasView: UIView, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate,
                              UIDropInteractionDelegate, UITextViewDelegate {
    var composition = SSTVComposition()
    /// Canvas size in pixels (the TX mode's).
    var canvasSize = CGSize(width: 320, height: 256) {
        didSet {
            guard canvasSize != oldValue else { return }
            changed(undoable: false)
            setNeedsLayout()
        }
    }
    /// The mode sends brightness only (Robot 8): the picture is shown grey,
    /// as it will go out. The composition keeps its colours.
    var grayscale = false { didSet { if grayscale != oldValue { setNeedsDisplay() } } }
    /// The picture changed (for saving).
    var onChange: (() -> Void)?
    /// Another layer selected, or the selected one changed (for the controls).
    var onSelect: ((SSTVLayer?) -> Void)?
    /// A picture from another app, to keep before using it (its file in
    /// the TX folder; nil: it could not be kept).
    var keepImage: ((NSItemProvider, @escaping @MainActor (URL?) -> Void) -> Void)?
    /// While sending: how far down the picture is on the air (0…1), a line
    /// on the row going out; nil otherwise.
    var sendProgress: Double? { didSet { if sendProgress != oldValue { setNeedsDisplay() } } }

    private(set) var selectedID: UUID? {
        didSet {
            if selectedID != oldValue { onSelect?(selected) }
            trashButton.isEnabled = selectedID != nil
            biggerButton.isEnabled = selectedID != nil
            smallerButton.isEnabled = selectedID != nil
            setNeedsDisplay()
        }
    }

    /// Removes the selected layer: in the empty space beside the picture
    /// (bottom right), or over its corner when there is none.
    private let trashButton = UIButton(type: .system)
    /// Undo and redo, above the trash (their actions and state: the panel).
    let undoButton = UIButton(type: .system)
    let redoButton = UIButton(type: .system)
    /// The selected layer 20% bigger / smaller (right column, at the top).
    private let biggerButton = UIButton(type: .system)
    private let smallerButton = UIButton(type: .system)
    /// The panel's editor controls, in the left column, top to bottom.
    var leftControls: [UIView] = [] {
        didSet {
            for v in oldValue where !leftControls.contains(v) { v.removeFromSuperview() }
            for v in leftControls { addSubview(v) }
            setNeedsLayout()
        }
    }
    /// Width of each column beside the picture (points).
    static let sideColumn: CGFloat = 56

    var selected: SSTVLayer? { composition.data.layers.first { $0.id == selectedID } }

    private var rendered: CGImage?
    private var editingID: UUID?
    private let editor = UITextView()
    private let undo = UndoManager()
    override var undoManager: UndoManager? { undo }

    private enum Drag {
        case background(offset: CGPoint)
        case move(original: SSTVLayer)
        case resize(handle: Handle, original: SSTVLayer)
    }

    private enum Handle: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }
    }

    /// How far from a handle a touch still takes it (points).
    private static let handleReach: CGFloat = 22

    private var drag: Drag?
    private var pinchStart: (zoom: Double, layer: SSTVLayer?)?
    private var gestureSnapshot: SSTVCompositionData?
    /// A layer dragged out of the picture (the part sent): let go there, it
    /// is deleted; it shows red with a bin meanwhile.
    private var deleteArmed = false {
        didSet { if deleteArmed != oldValue { setNeedsDisplay() } }
    }
    private static var clipboard: SSTVLayer?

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
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.require(toFail: doubleTap)
        addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        addInteraction(UIContextMenuInteraction(delegate: self))
        addInteraction(UIDropInteraction(delegate: self))
        undo.levelsOfUndo = 50

        for (b, symbol, label) in [(undoButton, "arrow.uturn.backward", "Undo"),
                                   (redoButton, "arrow.uturn.forward", "Redo"), (trashButton, "trash", "Delete")] {
            b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 24)),
                       for: .normal)
            b.accessibilityLabel = label
            b.isEnabled = false
            b.layer.cornerRadius = 22
            addSubview(b)
        }
        trashButton.addAction(UIAction { [weak self] _ in self?.deleteSelected() }, for: .touchUpInside)
        for (b, symbol, label, factor) in [(biggerButton, "plus", "Bigger", 1.2), (smallerButton, "minus", "Smaller", 1 / 1.2)] {
            // As undo, redo and trash: the symbol only, blue (grey when off).
            b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 24)),
                       for: .normal)
            b.accessibilityLabel = label
            b.isEnabled = false
            b.addAction(UIAction { [weak self] _ in self?.scaleSelected(by: factor) }, for: .touchUpInside)
            addSubview(b)
        }

        editor.isHidden = true
        editor.delegate = self
        editor.backgroundColor = UIColor(white: 0.12, alpha: 0.95)
        editor.textColor = .white
        editor.layer.cornerRadius = 4
        editor.layer.borderWidth = 1
        editor.layer.borderColor = UIColor.tintColor.cgColor
        editor.autocapitalizationType = .allCharacters
        editor.autocorrectionType = .no
        editor.spellCheckingType = .no
        editor.font = .systemFont(ofSize: 36, weight: .semibold)
        setUpEditPanel()
    }

    override var canBecomeFirstResponder: Bool { true }

    // MARK: Changes and undo

    /// Redraws after a change; `undoable`: the state before goes on the
    /// undo stack (`before`, or the current state if nil).
    func changed(undoable: Bool = true, before: SSTVCompositionData? = nil) {
        if undoable, let before, before != composition.data { registerUndo(before) }
        composition.fitTexts()
        rendered = composition.render(width: Int(canvasSize.width), height: Int(canvasSize.height), skipping: nil)?.image
        setNeedsDisplay()
        if selected == nil, selectedID != nil { selectedID = nil }
        onChange?()
    }

    /// Changes the picture, undoably.
    func edit(_ change: (inout SSTVCompositionData) -> Void) {
        let before = composition.data
        change(&composition.data)
        changed(before: before)
        onSelect?(selected)
    }

    private func registerUndo(_ state: SSTVCompositionData) {
        undo.registerUndo(withTarget: self) { view in
            let now = view.composition.data
            view.composition.data = state
            view.changed(undoable: false)
            view.registerUndo(now)
            view.onSelect?(view.selected)
        }
    }

    private var coalesceTime = Date.distantPast

    /// Changes the selected layer. `coalesce`: changes less than a second
    /// apart (a colour being picked) are one undo step.
    func updateSelected(coalesce: Bool = false, _ change: (inout SSTVLayer) -> Void) {
        guard let id = selectedID, let i = composition.data.layers.firstIndex(where: { $0.id == id }) else { return }
        if coalesce {
            if Date().timeIntervalSince(coalesceTime) > 1 { registerUndo(composition.data) }
            coalesceTime = Date()
            change(&composition.data.layers[i])
            changed(undoable: false)
            onSelect?(selected)
            return
        }
        edit { d in change(&d.layers[i]) }
    }

    func select(_ id: UUID?) {
        selectedID = id
    }

    // MARK: Geometry

    /// The two columns beside the picture, each spread evenly over the
    /// height: left, `leftControls`; right, bigger, smaller, undo, redo,
    /// trash.
    override func layoutSubviews() {
        super.layoutSubviews()
        let col = Self.sideColumn, margin: CGFloat = 14
        /// Views spread evenly over the column's height, `margin` clear of
        /// the edges (smaller when they do not fit).
        func spread(_ views: [UIView], x: (CGFloat) -> CGFloat, sizes: [CGSize]) {
            guard !views.isEmpty else { return }
            let room = bounds.height - 2 * margin
            let need = sizes.reduce(0) { $0 + $1.height }
            let k = need > room ? room / need : 1
            let free = room - need * k
            let step = views.count > 1 ? free / CGFloat(views.count - 1) : 0
            var y = bounds.minY + margin + (views.count > 1 ? 0 : free / 2)
            for (v, sz) in zip(views, sizes) {
                let h = (sz.height * k).rounded(), w = min(sz.width, col - 6)
                v.frame = CGRect(x: x(w).rounded(), y: y.rounded(), width: w, height: h)
                bringSubviewToFront(v)
                y += h + step
            }
        }
        // Left: the panel's controls.
        let leftSizes = leftControls.map { v -> CGSize in
            let h = max(v.intrinsicContentSize.height, 32)
            return CGSize(width: max(v.intrinsicContentSize.width, h), height: h)
        }
        spread(leftControls, x: { (col - $0) / 2 }, sizes: leftSizes)
        // Right: bigger, smaller, undo, redo, trash.
        let right: [UIView] = [biggerButton, smallerButton, undoButton, redoButton, trashButton]
        spread(right, x: { self.bounds.maxX - col + (col - $0) / 2 },
               sizes: Array(repeating: CGSize(width: 44, height: 44), count: right.count))
    }

    /// Where the canvas is drawn in the view, and its scale (points per pixel).
    /// Between the two side columns.
    private var pictureRect: (rect: CGRect, scale: CGFloat) {
        let area = bounds.insetBy(dx: Self.sideColumn, dy: 0)
        let s = max(min(area.width / canvasSize.width, area.height / canvasSize.height), 0.01)
        let w = canvasSize.width * s, h = canvasSize.height * s
        return (CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h), s)
    }

    private func toCanvas(_ p: CGPoint) -> CGPoint {
        let (r, s) = pictureRect
        return CGPoint(x: (p.x - r.minX) / s, y: (p.y - r.minY) / s)
    }

    private func toView(_ c: CGRect) -> CGRect {
        let (r, s) = pictureRect
        return CGRect(x: r.minX + c.minX * s, y: r.minY + c.minY * s, width: c.width * s, height: c.height * s)
    }

    private func layer(at p: CGPoint) -> SSTVLayer? {
        composition.data.layers.last { $0.rect.insetBy(dx: -6, dy: -6).contains(p) }
    }

    private func handleRects(_ l: SSTVLayer) -> [(Handle, CGRect)] {
        let r = toView(l.rect).insetBy(dx: -1, dy: -1)
        let k: CGFloat = 14
        func box(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x - k / 2, y: y - k / 2, width: k, height: k) }
        return [(.topLeft, box(r.minX, r.minY)), (.topRight, box(r.maxX, r.minY)),
                (.bottomLeft, box(r.minX, r.maxY)), (.bottomRight, box(r.maxX, r.maxY))]
    }

    /// The handle of the selected layer nearest a point, within reach.
    private func handle(at v: CGPoint) -> Handle? {
        guard let l = selected else { return nil }
        let near = handleRects(l).map { h, r in (h, hypot(r.midX - v.x, r.midY - v.y)) }
            .filter { $0.1 <= Self.handleReach }
        return near.min { $0.1 < $1.1 }?.0
    }

    // MARK: Drawing

    override func draw(_ dirty: CGRect) {
        UIColor.black.setFill()
        UIRectFill(bounds)
        let (rect, _) = pictureRect
        if rendered == nil {
            composition.fitTexts()
            rendered = composition.render(width: Int(canvasSize.width), height: Int(canvasSize.height), skipping: nil)?.image
        }
        if let rendered, let ctx = UIGraphicsGetCurrentContext() {
            ctx.interpolationQuality = .medium
            UIImage(cgImage: rendered).draw(in: rect)
            if grayscale {
                // Saturation from a grey: the colours go, the brightness stays.
                ctx.saveGState()
                ctx.clip(to: rect)
                ctx.setBlendMode(.saturation)
                ctx.setFillColor(UIColor(white: 0.5, alpha: 1).cgColor)
                ctx.fill(rect)
                ctx.restoreGState()
            }
        }
        UIColor(white: 0.4, alpha: 1).setStroke()
        UIBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5)).stroke()
        if let f = sendProgress {
            // The rows sent so far a little darker, a red line on the row going out.
            let y = (rect.minY + rect.height * CGFloat(min(max(f, 0), 1))).rounded()
            UIColor(white: 0, alpha: 0.35).setFill()
            UIRectFillUsingBlendMode(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: y - rect.minY), .normal)
            UIColor.systemRed.setFill()
            UIRectFill(CGRect(x: rect.minX, y: y - 1, width: rect.width, height: 2))
        }
        if composition.background == nil, composition.data.layers.isEmpty {
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.secondaryLabel]
            let s = "Drop a picture here, or drag one from the TX strip" as NSString
            let size = s.size(withAttributes: a)
            s.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: a)
        }
        if deleteArmed, let l = selected {
            // Out of the picture: red, with a bin, to be deleted.
            let r = toView(l.rect)
            UIColor.systemRed.withAlphaComponent(0.4).setFill()
            UIRectFillUsingBlendMode(r, .normal)
            UIColor.systemRed.setStroke()
            let border = UIBezierPath(rect: r.insetBy(dx: -1, dy: -1))
            border.lineWidth = 2
            border.stroke()
            let side = min(36, max(16, min(r.width, r.height) * 0.5))
            let bin = UIImage(systemName: "trash.fill")?
                .withConfiguration(UIImage.SymbolConfiguration(pointSize: side))
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            if let bin {
                bin.draw(at: CGPoint(x: r.midX - bin.size.width / 2, y: r.midY - bin.size.height / 2))
            }
        } else if let l = selected, editingID == nil {
            let r = toView(l.rect)
            let path = UIBezierPath(rect: r.insetBy(dx: -1, dy: -1))
            path.lineWidth = 1
            path.setLineDash([4, 3], count: 2, phase: 0)
            tintColor.setStroke()
            path.stroke()
            for (_, h) in handleRects(l) {
                UIColor.white.setFill()
                UIRectFill(h)
                tintColor.setStroke()
                UIBezierPath(rect: h).stroke()
            }
        }
    }

    // MARK: Touches

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        endEditing()
        becomeFirstResponder()
        let p = toCanvas(g.location(in: self))
        selectedID = layer(at: p)?.id
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        let p = toCanvas(g.location(in: self))
        if let l = layer(at: p) {
            selectedID = l.id
            if l.kind == .text { beginEditing(l) }
            return
        }
        endEditing()
        selectedID = nil
        if composition.background != nil {
            edit { $0.zoom = 1; $0.offsetX = 0; $0.offsetY = 0 }
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        false
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let s = pictureRect.scale
        switch g.state {
        case .began:
            endEditing()
            gestureSnapshot = composition.data
            let start = g.location(in: self)
            let v = CGPoint(x: start.x - g.translation(in: self).x, y: start.y - g.translation(in: self).y)
            if let l = selected, let h = handle(at: v) {
                drag = .resize(handle: h, original: l)
            } else if let l = selected {
                // A layer selected: the touch moves it (another layer
                // under the finger takes its place).
                let p = toCanvas(v)
                var moved = l
                if !l.rect.insetBy(dx: -6, dy: -6).contains(p), let other = layer(at: p) { moved = other }
                selectedID = moved.id
                drag = .move(original: moved)
            } else if let l = layer(at: toCanvas(v)) {
                selectedID = l.id
                drag = .move(original: l)
            } else {
                selectedID = nil
                drag = composition.background == nil ? nil
                    : .background(offset: CGPoint(x: composition.data.offsetX, y: composition.data.offsetY))
            }
        case .changed:
            guard let drag else { return }
            let t = g.translation(in: self)
            switch drag {
            case .background(let offset):
                composition.data.offsetX = offset.x + t.x / s
                composition.data.offsetY = offset.y + t.y / s
            case .move(let original):
                set(original.id) { l in
                    l.x = original.x + t.x / s
                    l.y = original.y + t.y / s
                }
                deleteArmed = !pictureRect.rect.contains(g.location(in: self))
            case .resize(let h, let original):
                resize(original, handle: h, dx: t.x / s, dy: t.y / s)
            }
            changed(undoable: false)
        default:
            // Let go out of the picture: the layer goes (undo puts it back
            // where it was).
            if g.state == .ended, deleteArmed, case .move(let original)? = drag {
                composition.data.layers.removeAll { $0.id == original.id }
                selectedID = nil
                changed(undoable: true, before: gestureSnapshot)
            } else if drag != nil, let before = gestureSnapshot, before != composition.data {
                registerUndo(before)
            }
            deleteArmed = false
            drag = nil
            gestureSnapshot = nil
            onSelect?(selected)
        }
    }

    /// Pinch: the selected layer grows or shrinks (texts: the font), or
    /// with nothing selected the background zooms.
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            endEditing()
            gestureSnapshot = composition.data
            pinchStart = (composition.data.zoom, selected)
        case .changed:
            guard let start = pinchStart else { return }
            let f = Double(g.scale)
            if let o = start.layer {
                set(o.id) { l in
                    let cx = o.x + o.width / 2, cy = o.y + o.height / 2
                    switch o.kind {
                    case .text:
                        l.fontSize = max(6, min(200, o.fontSize * f))
                        let size = self.composition.naturalSize(l)
                        l.width = Double(size.width)
                        l.height = Double(size.height)
                        l.x = cx - l.width / 2
                        l.y = cy - l.height / 2
                    case .image:
                        let k = max(f, 12 / max(min(o.width, o.height), 1))
                        l.width = o.width * k
                        l.height = o.height * k
                        l.x = cx - l.width / 2
                        l.y = cy - l.height / 2
                    }
                }
            } else if composition.background != nil {
                composition.data.zoom = min(max(start.zoom * f, 0.2), 10)
            }
            changed(undoable: false)
        default:
            if let before = gestureSnapshot, before != composition.data { registerUndo(before) }
            gestureSnapshot = nil
            pinchStart = nil
            onSelect?(selected)
        }
    }

    private func set(_ id: UUID, _ change: (inout SSTVLayer) -> Void) {
        if let i = composition.data.layers.firstIndex(where: { $0.id == id }) { change(&composition.data.layers[i]) }
    }

    /// dx, dy: canvas pixels (y down).
    private func resize(_ o: SSTVLayer, handle: Handle, dx: Double, dy: Double) {
        set(o.id) { l in
            let left = handle.isLeft, top = handle.isTop
            switch o.kind {
            case .text:
                // The text grows or shrinks as a whole, the opposite corner
                // fixed; the box follows the text.
                let f = max(max(o.width + (left ? -dx : dx), 16) / o.width, max(o.height + (top ? -dy : dy), 10) / o.height)
                l.fontSize = max(6, min(200, o.fontSize * f))
                let size = self.composition.naturalSize(l)
                l.width = Double(size.width)
                l.height = Double(size.height)
                l.x = left ? o.x + o.width - l.width : o.x
                l.y = top ? o.y + o.height - l.height : o.y
            case .image:
                // Proportions kept, the opposite corner fixed.
                let f = max(max(o.width + (left ? -dx : dx), 12) / o.width, max(o.height + (top ? -dy : dy), 12) / o.height)
                l.width = o.width * f
                l.height = o.height * f
                l.x = left ? o.x + o.width - l.width : o.x
                l.y = top ? o.y + o.height - l.height : o.y
            }
        }
    }

    // MARK: Layers

    /// Nothing selected (no handles).
    func deselect() {
        guard selectedID != nil else { return }
        selectedID = nil
        setNeedsDisplay()
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        edit { $0.layers.removeAll { $0.id == id } }
        selectedID = nil
    }

    private func copySelected() {
        Self.clipboard = selected
    }

    private func paste(at p: CGPoint? = nil) {
        guard var l = Self.clipboard else { return }
        l.id = UUID()
        if let p {
            l.x = p.x - l.width / 2
            l.y = p.y - l.height / 2
        } else {
            l.x += 10
            l.y += 10
        }
        Self.clipboard = l
        edit { $0.layers.append(l) }
        selectedID = l.id
    }

    private func duplicateSelected() {
        copySelected()
        paste()
    }

    private func bringToFront() {
        guard let id = selectedID else { return }
        edit { d in
            if let i = d.layers.firstIndex(where: { $0.id == id }) { d.layers.append(d.layers.remove(at: i)) }
        }
    }

    private func sendToBack() {
        guard let id = selectedID else { return }
        edit { d in
            if let i = d.layers.firstIndex(where: { $0.id == id }) { d.layers.insert(d.layers.remove(at: i), at: 0) }
        }
    }

    private func useAsBackground() {
        guard let l = selected, l.kind == .image else { return }
        edit { d in
            d.layers.removeAll { $0.id == l.id }
            d.backgroundPath = l.path
            d.zoom = 1; d.offsetX = 0; d.offsetY = 0
        }
        selectedID = nil
    }

    func removeBackground() {
        edit { $0.backgroundPath = nil }
    }

    func clearAll() {
        edit { $0 = SSTVCompositionData() }
        selectedID = nil
    }

    /// A picture file as the background (fitted again).
    func setBackground(_ url: URL) {
        let url = SSTVStorage.keep(url)
        guard composition.image(url.path) != nil else { return }
        edit { d in
            d.backgroundPath = url.path
            d.zoom = 1; d.offsetX = 0; d.offsetY = 0
        }
        selectedID = nil
    }

    /// A picture file as a thumbnail a third of the canvas wide, at `point`
    /// (canvas pixels; nil: the middle).
    func addPicture(_ url: URL, at point: CGPoint? = nil) {
        let url = SSTVStorage.keep(url)
        guard let img = composition.image(url.path) else { return }
        let p = point ?? CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        let w = canvasSize.width / 3
        let h = w * img.size.height / max(img.size.width, 1)
        let l = SSTVLayer.image(url, center: p, size: CGSize(width: w, height: h))
        edit { $0.layers.append(l) }
        selectedID = l.id
    }

    // MARK: Text editing

    /// A new text in the middle (or at `point`, canvas pixels), being edited.
    func addText(at point: CGPoint? = nil) {
        endEditing()
        let before = composition.data
        let p = point ?? CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        let l = SSTVLayer.text("Text", at: p)
        composition.data.layers.append(l)
        changed(undoable: false)
        selectedID = l.id
        if let l = selected { beginEditing(l, before: before) }
    }

    /// The selected layer bigger or smaller (`factor`, 1.2 or 1/1.2): a
    /// text's font (12…120 px, its box follows, its middle stays), a
    /// picture's size around its middle (24 px wide … 1.5 × the canvas).
    func scaleSelected(by factor: Double) {
        guard let l = selected else { return }
        endEditing()
        let cx = l.x + l.width / 2, cy = l.y + l.height / 2
        var n = l
        if n.kind == .text {
            n.fontSize = min(max((n.fontSize * factor).rounded(), 12), 120)
            let size = composition.naturalSize(n)
            n.width = Double(size.width)
            n.height = Double(size.height)
        } else {
            let w = min(max(n.width * factor, 24), Double(canvasSize.width) * 1.5)
            n.height *= w / max(n.width, 1)
            n.width = w
        }
        n.x = cx - n.width / 2
        n.y = cy - n.height / 2
        guard n != l else { return }
        edit { d in
            if let i = d.layers.firstIndex(where: { $0.id == l.id }) { d.layers[i] = n }
        }
    }

    func editSelectedText() {
        if let l = selected, l.kind == .text { beginEditing(l) }
    }

    /// The picture as it was when the editing began (one undo step).
    private var editBefore: SSTVCompositionData?
    /// The editing panel: the picture with the text as typed, and the text,
    /// above the keyboard (on the canvas without one on screen).
    private let editPanel = UIView()
    private let editPreview = UIImageView()
    private let editDone = UIButton(type: .system)
    private var keyboardTop: CGFloat?

    private func setUpEditPanel() {
        editPanel.backgroundColor = UIColor(white: 0.1, alpha: 0.97)
        editPanel.layer.cornerRadius = 10
        editPanel.layer.borderWidth = 1
        editPanel.layer.borderColor = UIColor(white: 0.35, alpha: 1).cgColor
        editPanel.layer.shadowColor = UIColor.black.cgColor
        editPanel.layer.shadowOpacity = 0.6
        editPanel.layer.shadowRadius = 12
        editPreview.contentMode = .scaleAspectFit
        editPreview.backgroundColor = .black
        editPreview.layer.magnificationFilter = .linear
        editPanel.addSubview(editPreview)
        editor.removeFromSuperview()
        editPanel.addSubview(editor)
        var c = UIButton.Configuration.filled()
        c.title = "Done"
        editDone.configuration = c
        editDone.addAction(UIAction { [weak self] _ in self?.endEditing() }, for: .touchUpInside)
        editPanel.addSubview(editDone)
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] n in
            let frame = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            MainActor.assumeIsolated { self?.keyboardChanged(frame) }
        }
        nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboardChanged(nil) }
        }
    }

    private func keyboardChanged(_ screenFrame: CGRect?) {
        if let f = screenFrame, let w = window {
            let k = w.convert(f, from: w.screen.coordinateSpace)
            // A docked keyboard (not the bar of a hardware keyboard).
            keyboardTop = k.height > 150 && k.minY < w.bounds.maxY ? k.minY : nil
        } else {
            keyboardTop = nil
        }
        if editingID != nil { layOutEditPanel(animated: true) }
    }

    /// Above the keyboard, as tall as it can be (at most 360 points); on
    /// the canvas without a keyboard.
    private func layOutEditPanel(animated: Bool) {
        guard let w = window else { return }
        if editPanel.superview !== w { w.addSubview(editPanel) }
        let top = w.safeAreaInsets.top + 8
        let frame: CGRect
        if let kt = keyboardTop {
            let h = min(max(kt - 10 - top, 120), 360)
            frame = CGRect(x: 16, y: kt - 10 - h, width: w.bounds.width - 32, height: h)
        } else {
            let c = convert(bounds, to: w)
            let h = min(c.height, 300)
            frame = CGRect(x: c.minX, y: c.minY, width: max(c.width, 560), height: h)
        }
        let apply = {
            self.editPanel.frame = frame
            let pad: CGFloat = 10
            let ph = frame.height - 2 * pad
            let pw = min(ph * self.canvasSize.width / max(self.canvasSize.height, 1), frame.width * 0.55)
            self.editPreview.frame = CGRect(x: pad, y: pad, width: pw, height: ph)
            let x = self.editPreview.frame.maxX + 12
            let doneSize = CGSize(width: 84, height: 36)
            self.editor.frame = CGRect(x: x, y: pad, width: frame.width - x - pad, height: ph - doneSize.height - 8)
            self.editDone.frame = CGRect(x: frame.width - pad - doneSize.width, y: frame.height - pad - doneSize.height,
                                         width: doneSize.width, height: doneSize.height)
        }
        if animated { UIView.animate(withDuration: 0.25, animations: apply) } else { apply() }
    }

    /// The picture with the text as typed, the text marked.
    private func updateEditPreview() {
        guard let id = editingID, let l = composition.data.layers.first(where: { $0.id == id }),
              let pic = composition.render(width: Int(canvasSize.width), height: Int(canvasSize.height))?.image else { return }
        let scale: CGFloat = 2
        let size = CGSize(width: canvasSize.width * scale, height: canvasSize.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        editPreview.image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            ctx.cgContext.interpolationQuality = .medium
            UIImage(cgImage: pic).draw(in: CGRect(origin: .zero, size: size))
            let r = CGRect(x: l.x * scale, y: l.y * scale, width: l.width * scale, height: l.height * scale)
            let path = UIBezierPath(rect: r.insetBy(dx: -2, dy: -2))
            path.lineWidth = 2
            path.setLineDash([6, 4], count: 2, phase: 0)
            UIColor.tintColor.setStroke()
            path.stroke()
        }
    }

    private func beginEditing(_ l: SSTVLayer, before: SSTVCompositionData? = nil) {
        endEditing()
        editBefore = before ?? composition.data
        editingID = l.id
        setNeedsDisplay()
        editor.text = l.text
        editor.textAlignment = [.left, .center, .right][min(max(l.alignment, 0), 2)]
        editor.isHidden = false
        layOutEditPanel(animated: false)
        updateEditPreview()
        editor.becomeFirstResponder()
        editor.selectAll(nil)
    }

    /// The text follows the typing, on the canvas and in the panel.
    func textViewDidChange(_ textView: UITextView) {
        guard let id = editingID else { return }
        set(id) { $0.text = textView.text ?? "" }
        changed(undoable: false)
        updateEditPreview()
    }

    /// Ends the text being edited (an empty text goes): one undo step.
    func endEditing() {
        guard let id = editingID else { return }
        let text = editor.text ?? ""
        editingID = nil
        editor.resignFirstResponder()
        editPanel.removeFromSuperview()
        let before = editBefore ?? composition.data
        editBefore = nil
        set(id) { $0.text = text }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            composition.data.layers.removeAll { $0.id == id }
        }
        changed(before: before)
        onSelect?(selected)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        endEditing()
    }

    // MARK: Context menu

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        endEditing()
        let p = toCanvas(location)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            if let l = self.layer(at: p) {
                self.selectedID = l.id
                var items: [UIMenuElement] = []
                if l.kind == .text {
                    items.append(UIAction(title: "Edit Text", image: UIImage(systemName: "character.cursor.ibeam")) { [weak self] _ in
                        self?.editSelectedText()
                    })
                }
                items += [
                    UIAction(title: "Bring to Front", image: UIImage(systemName: "square.3.layers.3d.top.filled")) { [weak self] _ in
                        self?.bringToFront()
                    },
                    UIAction(title: "Send to Back", image: UIImage(systemName: "square.3.layers.3d.bottom.filled")) { [weak self] _ in
                        self?.sendToBack()
                    },
                    UIAction(title: "Duplicate", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                        self?.duplicateSelected()
                    },
                    UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.copySelected() },
                ]
                if l.kind == .image {
                    items.append(UIAction(title: "Use as Background", image: UIImage(systemName: "photo")) { [weak self] _ in
                        self?.useAsBackground()
                    })
                }
                items.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.deleteSelected()
                    },
                ]))
                return UIMenu(children: items)
            }
            var items: [UIMenuElement] = [
                UIAction(title: "Add Text Here", image: UIImage(systemName: "textformat")) { [weak self] _ in
                    self?.addText(at: p)
                },
            ]
            if Self.clipboard != nil {
                items.append(UIAction(title: "Paste", image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
                    self?.paste(at: p)
                })
            }
            var destructive: [UIMenuElement] = []
            if self.composition.background != nil {
                destructive.append(UIAction(title: "Remove Background", image: UIImage(systemName: "photo.badge.minus")) { [weak self] _ in
                    self?.removeBackground()
                })
            }
            if !self.composition.data.layers.isEmpty || self.composition.background != nil {
                destructive.append(UIAction(title: "Clear All", image: UIImage(systemName: "xmark.square"),
                                            attributes: .destructive) { [weak self] _ in
                    self?.clearAll()
                })
            }
            if !destructive.isEmpty { items.append(UIMenu(options: .displayInline, children: destructive)) }
            return UIMenu(children: items)
        }
    }

    // MARK: Drops

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.items.contains { $0.localObject is URL } || session.canLoadObjects(ofClass: UIImage.self)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        let p = toCanvas(session.location(in: self))
        guard let item = session.items.first else { return }
        if let url = item.localObject as? URL {
            dropped(url, at: p, fromOtherApp: false)
        } else {
            keepImage?(item.itemProvider) { [weak self] url in
                if let url { self?.dropped(url, at: p, fromOtherApp: true) }
            }
        }
    }

    /// A picture dropped on the canvas; true: from another app (kept in the
    /// TX folder meanwhile).
    var onDropped: ((URL, Bool) -> Void)?

    /// A picture dragged here at once from the browser (not a system drag):
    /// `point` in this view.
    func place(_ url: URL, at point: CGPoint) {
        dropped(url, at: toCanvas(point), fromOtherApp: false)
    }

    /// A TX picture (TX strip, or one from another app: kept in the TX
    /// folder) becomes the background, replacing the one there; a received
    /// one (Received strip, RX canvas) always a thumbnail where it is
    /// dropped, the canvas empty or not.
    private func dropped(_ url: URL, at p: CGPoint, fromOtherApp: Bool) {
        onDropped?(url, fromOtherApp)
        if SSTVStorage.isTXPicture(url) {
            setBackground(url)
        } else {
            addPicture(url, at: p)
        }
    }
}
