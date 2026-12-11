import AppKit
import ShackCore
import X6100Kit

// MARK: Model (SSTVColor, SSTVLayer, SSTVCompositionData: ShackCore)

extension SSTVColor {
    init(_ c: NSColor) {
        let s = c.usingColorSpace(.sRGB) ?? .white
        self.init(r: Double(s.redComponent), g: Double(s.greenComponent), b: Double(s.blueComponent), a: Double(s.alphaComponent))
    }

    var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

/// The TX picture and its drawing.
final class SSTVComposition {
    var data = SSTVCompositionData()
    private var images: [String: NSImage] = [:]
    /// Fills in the placeholders of the texts when drawing.
    var resolve: (String) -> String = { $0 }

    var background: NSImage? { data.backgroundPath.flatMap(image) }

    func image(_ path: String) -> NSImage? {
        if let i = images[path] { return i }
        guard let i = NSImage(contentsOfFile: path), i.size.width > 0 else { return nil }
        images[path] = i
        return i
    }

    @discardableResult
    func setBackground(_ url: URL) -> Bool {
        guard image(url.path) != nil else { return false }
        data.backgroundPath = url.path
        data.zoom = 1
        data.offsetX = 0
        data.offsetY = 0
        return true
    }

    // MARK: Text

    func font(_ l: SSTVLayer) -> NSFont {
        NSFont(name: l.fontName, size: CGFloat(l.fontSize)) ?? .boldSystemFont(ofSize: CGFloat(l.fontSize))
    }

    func attributes(_ l: SSTVLayer, outline: Bool) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.alignment = [.left, .center, .right][min(max(l.alignment, 0), 2)]
        var a: [NSAttributedString.Key: Any] = [.font: font(l), .paragraphStyle: p, .foregroundColor: l.color.ns]
        if outline {
            // Stroke only, as wide as the outline on each side.
            a[.strokeColor] = l.outlineColor.ns
            a[.strokeWidth] = l.outlineWidth * 2 / max(l.fontSize, 1) * 100
        }
        return a
    }

    /// The size a text needs: its longest line, its lines, the outline.
    /// Measured left aligned: AppKit gives a centred or right aligned text
    /// the whole width it is offered (the box then spanned the canvas);
    /// the alignment does not change the size.
    func naturalSize(_ l: SSTVLayer) -> CGSize {
        let t = resolve(l.text)
        var a = attributes(l, outline: false)
        a[.paragraphStyle] = NSParagraphStyle.default
        let s = NSAttributedString(string: t.isEmpty ? " " : t, attributes: a)
        let r = s.boundingRect(with: CGSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(r.width) + 2 + l.outlineWidth * 2, height: ceil(r.height) + l.outlineWidth * 2)
    }

    /// Texts: as wide and as tall as their content, as on the iPad
    /// (2026-12-11; before, the width was set by hand and only the height
    /// followed). The width changes around the text's alignment (left: its
    /// left side stays; centre: its middle; right: its right side), so
    /// texts keep their place.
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

    /// Draws into the current graphics context, flipped, canvas pixels.
    func draw(width: Int, height: Int, skipping skip: UUID? = nil) {
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.current?.imageInterpolation = .high
        if let bg = background {
            let iw = bg.size.width, ih = bg.size.height
            let s = max(CGFloat(width) / iw, CGFloat(height) / ih) * CGFloat(data.zoom)
            let w = iw * s, h = ih * s
            let rect = NSRect(x: CGFloat(width) / 2 + CGFloat(data.offsetX) - w / 2,
                              y: CGFloat(height) / 2 + CGFloat(data.offsetY) - h / 2, width: w, height: h)
            bg.draw(in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        }
        for l in data.layers where l.id != skip {
            switch l.kind {
            case .image:
                guard let img = image(l.path) else { continue }
                img.draw(in: l.rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                if l.outlineWidth > 0 {
                    l.outlineColor.ns.setStroke()
                    let b = NSBezierPath(rect: l.rect.insetBy(dx: CGFloat(l.outlineWidth) / 2, dy: CGFloat(l.outlineWidth) / 2))
                    b.lineWidth = CGFloat(l.outlineWidth)
                    b.stroke()
                }
            case .text:
                let rect = l.rect.insetBy(dx: 0, dy: CGFloat(l.outlineWidth))
                let text = resolve(l.text)
                if l.outlineWidth > 0 {
                    NSAttributedString(string: text, attributes: attributes(l, outline: true))
                        .draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
                }
                NSAttributedString(string: text, attributes: attributes(l, outline: false))
                    .draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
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
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        draw(width: width, height: height, skipping: skip)
        NSGraphicsContext.restoreGraphicsState()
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
/// and its editor.
///
/// - Drop a picture: a TX picture (TX strip, or from the Finder: kept in
///   the TX folder) becomes the background, replacing the one there; a
///   received one (Received strip, RX canvas) always a thumbnail where it
///   is dropped (2026-12-11, as the iPad). "Use as Background" in a
///   thumbnail's menu makes it the background.
/// - Click a layer to select it; drag to move; drag a corner handle to
///   resize (texts: the font grows with it, the box follows the text).
///   Double-click a text to edit it. A layer dragged out of
///   the picture (the part sent) turns red with a bin: let go there, it is
///   deleted (⌘Z puts it back).
/// - With nothing selected, drag the background to move it, scroll or
///   pinch to zoom it, double-click to fit it again.
/// - ⌫ deletes, arrows nudge (⇧: 10 px), ⌘C ⌘X ⌘V ⌘D, ⌘Z ⇧⌘Z.
/// - Right-click: Add Text, Bring to Front, Send to Back, Duplicate,
///   Use as Background, Delete, Remove Background, Clear.
/// - Font… (font panel) and the colour wells act on the selected layer.
final class SSTVTXCanvasView: NSView, NSTextFieldDelegate, NSMenuItemValidation {
    var composition = SSTVComposition()
    /// Canvas size in pixels (the TX mode's).
    var canvasSize = NSSize(width: 320, height: 256) { didSet { if canvasSize != oldValue { changed(undoable: false) } } }
    /// The mode sends brightness only (Robot 8): the picture is shown grey,
    /// as it will go out. The composition keeps its colours.
    var grayscale = false { didSet { if grayscale != oldValue { needsDisplay = true } } }
    /// The picture changed (for saving).
    var onChange: (() -> Void)?
    /// Another layer selected (for the controls).
    var onSelect: ((SSTVLayer?) -> Void)?
    /// While sending: how far down the picture is on the air (0…1), a line
    /// on the row going out; nil otherwise.
    var sendProgress: Double? { didSet { if sendProgress != oldValue { needsDisplay = true } } }

    private(set) var selectedID: UUID? {
        didSet {
            if selectedID != oldValue { onSelect?(selected) }
            needsDisplay = true
        }
    }

    var selected: SSTVLayer? { composition.data.layers.first { $0.id == selectedID } }

    private var rendered: CGImage?
    private var editingID: UUID?
    private let editor = NSTextField()

    private enum Drag {
        case background(start: NSPoint, offset: CGPoint)
        case move(start: NSPoint, original: SSTVLayer)
        case resize(handle: Handle, start: NSPoint, original: SSTVLayer)
    }

    private enum Handle: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }
    }

    private var drag: Drag?
    /// A layer dragged out of the picture (the part sent): let go there, it
    /// is deleted; it shows red with a bin meanwhile.
    private var deleteArmed = false {
        didSet { if deleteArmed != oldValue { needsDisplay = true } }
    }
    private var dragSnapshot: SSTVCompositionData?
    private static var clipboard: SSTVLayer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        registerForDraggedTypes([.fileURL])
        editor.isHidden = true
        editor.delegate = self
        editor.usesSingleLineMode = false
        editor.cell?.wraps = true
        editor.cell?.isScrollable = false
        editor.focusRingType = .none
        editor.font = .systemFont(ofSize: 36)
        addSubview(editor)
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    // MARK: Changes and undo

    /// Redraws after a change; `undoable`: the state before goes on the
    /// undo stack (`before`, or the current state if nil).
    func changed(undoable: Bool = true, before: SSTVCompositionData? = nil) {
        if undoable, let before, before != composition.data { registerUndo(before) }
        composition.fitTexts()
        rendered = composition.render(width: Int(canvasSize.width), height: Int(canvasSize.height), skipping: editingID)?.image
        needsDisplay = true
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
        undoManager?.registerUndo(withTarget: self) { view in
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
            return
        }
        edit { d in change(&d.layers[i]) }
    }

    // MARK: Geometry

    /// Where the canvas is drawn in the view, and its scale (points per pixel).
    private var pictureRect: (rect: NSRect, scale: CGFloat) {
        let s = min(bounds.width / canvasSize.width, bounds.height / canvasSize.height)
        let w = canvasSize.width * s, h = canvasSize.height * s
        return (NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h), s)
    }

    private func toCanvas(_ p: NSPoint) -> CGPoint {
        let (r, s) = pictureRect
        return CGPoint(x: (p.x - r.minX) / s, y: (r.maxY - p.y) / s)
    }

    private func toView(_ c: CGRect) -> NSRect {
        let (r, s) = pictureRect
        return NSRect(x: r.minX + c.minX * s, y: r.maxY - c.maxY * s, width: c.width * s, height: c.height * s)
    }

    private func layer(at p: CGPoint) -> SSTVLayer? {
        composition.data.layers.last { $0.rect.insetBy(dx: -3, dy: -3).contains(p) }
    }

    private func handleRects(_ l: SSTVLayer) -> [(Handle, NSRect)] {
        let r = toView(l.rect)
        let k: CGFloat = 7
        func box(_ x: CGFloat, _ y: CGFloat) -> NSRect { NSRect(x: x - k / 2, y: y - k / 2, width: k, height: k) }
        return [(.topLeft, box(r.minX, r.maxY)), (.topRight, box(r.maxX, r.maxY)),
                (.bottomLeft, box(r.minX, r.minY)), (.bottomRight, box(r.maxX, r.minY))]
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        let (rect, _) = pictureRect
        if rendered == nil {
            composition.fitTexts()
            rendered = composition.render(width: Int(canvasSize.width), height: Int(canvasSize.height), skipping: editingID)?.image
        }
        if let rendered, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.interpolationQuality = .medium
            ctx.draw(rendered, in: rect)
            if grayscale {
                // Saturation from a grey: the colours go, the brightness stays.
                ctx.saveGState()
                ctx.clip(to: rect)
                ctx.setBlendMode(.saturation)
                ctx.setFillColor(NSColor(calibratedWhite: 0.5, alpha: 1).cgColor)
                ctx.fill(rect)
                ctx.restoreGState()
            }
        }
        NSColor(calibratedWhite: 0.4, alpha: 1).setStroke()
        NSBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5)).stroke()
        if let f = sendProgress {
            // The rows sent so far a little darker, a red line on the row going out.
            let y = (rect.maxY - rect.height * CGFloat(min(max(f, 0), 1))).rounded()
            NSColor(calibratedWhite: 0, alpha: 0.35).setFill()
            NSRect(x: rect.minX, y: y, width: rect.width, height: rect.maxY - y).fill()
            NSColor.systemRed.setFill()
            NSRect(x: rect.minX, y: y - 1, width: rect.width, height: 2).fill()
        }
        if composition.background == nil, composition.data.layers.isEmpty {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]
            let s = "Drop a picture here" as NSString
            let size = s.size(withAttributes: a)
            s.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: a)
        }
        if deleteArmed, let l = selected {
            // Out of the picture: red, with a bin, to be deleted.
            let r = toView(l.rect)
            NSColor.systemRed.withAlphaComponent(0.4).setFill()
            r.fill(using: .sourceOver)
            NSColor.systemRed.setStroke()
            let border = NSBezierPath(rect: r.insetBy(dx: -1, dy: -1))
            border.lineWidth = 2
            border.stroke()
            let side = min(32, max(14, min(r.width, r.height) * 0.5))
            if let bin = NSImage(systemSymbolName: "trash.fill", accessibilityDescription: "Delete")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: side, weight: .regular)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))) {
                bin.draw(in: NSRect(x: r.midX - bin.size.width / 2, y: r.midY - bin.size.height / 2,
                                    width: bin.size.width, height: bin.size.height))
            }
        } else if let l = selected, editingID == nil {
            let r = toView(l.rect)
            let path = NSBezierPath(rect: r.insetBy(dx: -1, dy: -1))
            path.lineWidth = 1
            path.setLineDash([4, 3], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke()
            path.stroke()
            for (_, h) in handleRects(l) {
                NSColor.white.setFill()
                h.fill()
                NSColor.controlAccentColor.setStroke()
                NSBezierPath(rect: h).stroke()
            }
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        endEditing()
        window?.makeFirstResponder(self)
        let v = convert(event.locationInWindow, from: nil)
        let p = toCanvas(v)
        dragSnapshot = composition.data
        if let l = selected, let h = handleRects(l).first(where: { $0.1.insetBy(dx: -3, dy: -3).contains(v) })?.0 {
            drag = .resize(handle: h, start: v, original: l)
            return
        }
        if let l = layer(at: p) {
            selectedID = l.id
            if event.clickCount == 2, l.kind == .text {
                beginEditing(l)
                return
            }
            drag = .move(start: v, original: l)
            return
        }
        selectedID = nil
        if event.clickCount == 2 {
            edit { $0.zoom = 1; $0.offsetX = 0; $0.offsetY = 0 }
            return
        }
        if composition.background != nil {
            drag = .background(start: v, offset: CGPoint(x: composition.data.offsetX, y: composition.data.offsetY))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let v = convert(event.locationInWindow, from: nil)
        let s = pictureRect.scale
        switch drag {
        case .background(let start, let offset):
            composition.data.offsetX = offset.x + (v.x - start.x) / s
            composition.data.offsetY = offset.y - (v.y - start.y) / s
        case .move(let start, let original):
            set(original.id) { l in
                l.x = original.x + (v.x - start.x) / s
                l.y = original.y - (v.y - start.y) / s
            }
            deleteArmed = !pictureRect.rect.contains(v)
        case .resize(let handle, let start, let original):
            resize(original, handle: handle, dx: (v.x - start.x) / s, dy: -(v.y - start.y) / s)
        }
        changed(undoable: false)
    }

    override func mouseUp(with event: NSEvent) {
        // Let go out of the picture: the layer goes (undo puts it back
        // where it was).
        if deleteArmed, case .move(_, let original)? = drag {
            composition.data.layers.removeAll { $0.id == original.id }
            selectedID = nil
            changed(undoable: true, before: dragSnapshot)
        } else if drag != nil, let before = dragSnapshot, before != composition.data {
            registerUndo(before)
        }
        deleteArmed = false
        drag = nil
        dragSnapshot = nil
        onSelect?(selected)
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
                // fixed; the box follows the text (as on the iPad).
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

    override func scrollWheel(with event: NSEvent) {
        guard selected == nil, composition.background != nil else { return }
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
        zoomBackground(by: 1 + dy)
    }

    override func magnify(with event: NSEvent) {
        guard selected == nil, composition.background != nil else { return }
        zoomBackground(by: 1 + event.magnification)
    }

    private var zoomSnapshotTime = Date.distantPast

    private func zoomBackground(by f: CGFloat) {
        // One undo step per gesture (a pause of a second ends it).
        if Date().timeIntervalSince(zoomSnapshotTime) > 1 { registerUndo(composition.data) }
        zoomSnapshotTime = Date()
        composition.data.zoom = min(max(composition.data.zoom * Double(f), 0.2), 10)
        changed(undoable: false)
    }

    override func resetCursorRects() {
        if let l = selected {
            for (_, r) in handleRects(l) { addCursorRect(r.insetBy(dx: -3, dy: -3), cursor: .crosshair) }
        }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard selectedID != nil else { return super.keyDown(with: event) }
        let step: Double = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.specialKey {
        case .delete?, .deleteForward?: deleteLayer(nil)
        case .leftArrow?: updateSelected { $0.x -= step }
        case .rightArrow?: updateSelected { $0.x += step }
        case .upArrow?: updateSelected { $0.y -= step }
        case .downArrow?: updateSelected { $0.y += step }
        case .carriageReturn?, .enter?:
            if let l = selected, l.kind == .text { beginEditing(l) }
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "d", selectedID != nil {
            duplicateLayer(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc(delete:) func deleteLayer(_ sender: Any?) {
        guard let id = selectedID else { return }
        edit { $0.layers.removeAll { $0.id == id } }
        selectedID = nil
    }

    @objc(copy:) func copyLayer(_ sender: Any?) {
        Self.clipboard = selected
    }

    @objc(cut:) func cutLayer(_ sender: Any?) {
        copyLayer(sender)
        deleteLayer(sender)
    }

    @objc(paste:) func pasteLayer(_ sender: Any?) {
        guard var l = Self.clipboard else { return }
        l.id = UUID()
        l.x += 10
        l.y += 10
        Self.clipboard = l
        edit { $0.layers.append(l) }
        selectedID = l.id
    }

    @objc(duplicate:) func duplicateLayer(_ sender: Any?) {
        copyLayer(sender)
        pasteLayer(sender)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(deleteLayer(_:)), #selector(copyLayer(_:)), #selector(cutLayer(_:)), #selector(duplicateLayer(_:)):
            return selectedID != nil
        case #selector(pasteLayer(_:)):
            return Self.clipboard != nil
        default:
            return true
        }
    }

    // MARK: Text editing

    @objc func addText(_ sender: Any?) {
        let l = SSTVLayer.text("Text", at: CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
        edit { $0.layers.append(l) }
        selectedID = l.id
        if let l = selected { beginEditing(l) }
    }

    private func beginEditing(_ l: SSTVLayer) {
        editingID = l.id
        changed(undoable: false)
        // Room for the 36 pt font: at least 300 × 48, over the text, within the view.
        let t = toView(l.rect)
        let w = min(max(t.width, 300), bounds.width)
        let h = min(max(t.height, 48), bounds.height)
        let x = min(max(t.midX - w / 2, 0), bounds.width - w)
        let y = min(max(t.midY - h / 2, 0), bounds.height - h)
        editor.frame = NSRect(x: x, y: y, width: w, height: h)
        editor.stringValue = l.text
        editor.alignment = [.left, .center, .right][min(max(l.alignment, 0), 2)]
        editor.isHidden = false
        window?.makeFirstResponder(editor)
        editor.currentEditor()?.selectAll(nil)
    }

    private func endEditing() {
        guard let id = editingID else { return }
        let text = editor.stringValue
        editingID = nil
        editor.isHidden = true
        let before = composition.data
        set(id) { $0.text = text }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            composition.data.layers.removeAll { $0.id == id }
        }
        changed(before: before)
        window?.makeFirstResponder(self)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        endEditing()
    }

    /// Return ends the text, ⌥Return makes a new line.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                endEditing()
            }
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            endEditing()
            return true
        }
        return false
    }

    // MARK: Font panel

    @objc func changeFont(_ sender: NSFontManager?) {
        guard let fm = sender, let l = selected, l.kind == .text else { return }
        let f = fm.convert(composition.font(l))
        updateSelected {
            $0.fontName = f.fontName
            $0.fontSize = Double(f.pointSize)
        }
    }

    func showFontPanel() {
        guard let l = selected, l.kind == .text else { return }
        window?.makeFirstResponder(self)
        NSFontManager.shared.setSelectedFont(composition.font(l), isMultiple: false)
        NSFontManager.shared.orderFrontFontPanel(self)
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = toCanvas(convert(event.locationInWindow, from: nil))
        let m = NSMenu()
        func item(_ title: String, _ action: Selector) {
            m.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        if let l = layer(at: p) {
            selectedID = l.id
            if l.kind == .text { item("Edit Text", #selector(editSelected(_:))) }
            item("Bring to Front", #selector(bringToFront(_:)))
            item("Send to Back", #selector(sendToBack(_:)))
            item("Duplicate", #selector(duplicateLayer(_:)))
            if l.kind == .image { item("Use as Background", #selector(useAsBackground(_:))) }
            m.addItem(.separator())
            item("Delete", #selector(deleteLayer(_:)))
        } else {
            menuPoint = p
            item("Add Text Here", #selector(addTextHere(_:)))
            if Self.clipboard != nil { item("Paste", #selector(pasteLayer(_:))) }
            m.addItem(.separator())
            if composition.background != nil { item("Remove Background", #selector(removeBackground(_:))) }
            if !composition.data.layers.isEmpty || composition.background != nil { item("Clear All", #selector(clearAll(_:))) }
        }
        return m
    }

    private var menuPoint = CGPoint.zero

    @objc private func editSelected(_ sender: Any?) {
        if let l = selected { beginEditing(l) }
    }

    @objc private func addTextHere(_ sender: Any?) {
        let l = SSTVLayer.text("Text", at: menuPoint)
        edit { $0.layers.append(l) }
        selectedID = l.id
        if let l = selected { beginEditing(l) }
    }

    @objc private func bringToFront(_ sender: Any?) {
        guard let id = selectedID else { return }
        edit { d in
            if let i = d.layers.firstIndex(where: { $0.id == id }) { d.layers.append(d.layers.remove(at: i)) }
        }
    }

    @objc private func sendToBack(_ sender: Any?) {
        guard let id = selectedID else { return }
        edit { d in
            if let i = d.layers.firstIndex(where: { $0.id == id }) { d.layers.insert(d.layers.remove(at: i), at: 0) }
        }
    }

    @objc private func useAsBackground(_ sender: Any?) {
        guard let l = selected, l.kind == .image else { return }
        edit { d in
            d.layers.removeAll { $0.id == l.id }
            d.backgroundPath = l.path
            d.zoom = 1; d.offsetX = 0; d.offsetY = 0
        }
        selectedID = nil
    }

    @objc private func removeBackground(_ sender: Any?) {
        edit { $0.backgroundPath = nil }
    }

    @objc private func clearAll(_ sender: Any?) {
        edit { $0 = SSTVCompositionData() }
        selectedID = nil
    }

    // MARK: Drops

    private func imageURL(_ info: NSDraggingInfo) -> URL? {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.first { NSImage(contentsOf: $0) != nil }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        imageURL(sender) == nil ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let dropped = imageURL(sender) else { return false }
        let url = SSTVStorage.keep(dropped)
        guard let img = composition.image(url.path) else { return false }
        if SSTVStorage.isTXPicture(url) {
            edit { d in
                d.backgroundPath = url.path
                d.zoom = 1; d.offsetX = 0; d.offsetY = 0
            }
            selectedID = nil
            return true
        }
        // A thumbnail: a third of the canvas wide, where it was dropped.
        let p = toCanvas(convert(sender.draggingLocation, from: nil))
        let w = canvasSize.width / 3
        let h = w * img.size.height / max(img.size.width, 1)
        let l = SSTVLayer.image(url, center: p, size: CGSize(width: w, height: h))
        edit { $0.layers.append(l) }
        selectedID = l.id
        return true
    }
}
