import AppKit
import ShackCore
import X6100Kit

// DSCEntry (a call with its reply links) is ShackCore's, Codable, kept on
// disk by DSCArchive.

/// Colours and helpers shared by the DSC views: the firmware's
/// (dialog_dsc.c).
enum DSCStyle {
    static func rgb(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    static let panel = rgb(0x1c2229)
    static let panelSelected = rgb(0x222932)
    static let line = rgb(0x343d48)
    static let text = rgb(0xe8edf2)
    static let sub = rgb(0x96a3b0)
    static let select = rgb(0x5aaaff)
    static let ok = rgb(0x3aaa6e)
    static let bad = rgb(0xe04848)
    static let background = rgb(0x12161b)

    static func color(_ c: DSCCall.Category) -> NSColor {
        switch c {
        case .distress: return rgb(0xcd3030)
        case .urgency: return rgb(0xe88014)
        case .safety: return rgb(0xe2b028)
        case .routine: return rgb(0x7cc87a)
        case .selfTest: return rgb(0xa98be0)
        case .unknown: return rgb(0x5a6672)
        }
    }

    /// Dark text on the light category colours.
    static func darkText(_ c: DSCCall.Category) -> Bool {
        c == .safety || c == .routine || c == .selfTest
    }

    static func time(_ t: Double) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    static func khz(_ hz: Int) -> String {
        let k = Double(hz) / 1000
        return k.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(k))" : String(format: "%.1f", k)
    }

    /// The station's name from the database, nil if unknown or not an MMSI.
    static func name(_ id: String) -> String? {
        DSCStations.lookup(id)?.name
    }

    /// "Liberia - ship" → "Liberia ship"
    static func whereText(_ w: String) -> String { w.replacingOccurrences(of: " - ", with: " ") }

    static func hasStation(_ k: DSCCall.Kind) -> Bool { k != .allShips && k != .area && k != .unknown }

    /// The radio's little ship and coast station icons (dialog_dsc.c
    /// icon_ship, icon_coast), `s` tenths of a point per unit: 30 × 22 units.
    static func icon(_ k: DSCCall.Kind, scale s: CGFloat, color: NSColor) -> NSImage? {
        let coast = k == .coast
        let ship = k == .ship || k == .group || k == .sarAircraft || k == .beacon
        guard coast || ship else { return nil }
        let u = s / 10
        return NSImage(size: NSSize(width: 30 * u, height: 22 * u), flipped: true) { _ in
            color.set()
            if ship {
                let hull = NSBezierPath()
                hull.move(to: NSPoint(x: 0, y: 12 * u))
                hull.line(to: NSPoint(x: 30 * u, y: 12 * u))
                hull.line(to: NSPoint(x: 25 * u, y: 20 * u))
                hull.line(to: NSPoint(x: 5 * u, y: 20 * u))
                hull.close()
                hull.fill()
                NSBezierPath(roundedRect: NSRect(x: 8 * u, y: 5 * u, width: 12 * u, height: 7 * u), xRadius: u, yRadius: u).fill()
                NSRect(x: 12 * u, y: 0, width: 3 * u, height: 5 * u).fill()
            } else {
                let cx = 15 * u, top = 4 * u, bot = 22 * u - 1
                let p = NSBezierPath()
                p.lineWidth = max(1.5, 2 * u / 1.2)
                p.lineCapStyle = .round
                p.move(to: NSPoint(x: cx, y: top)); p.line(to: NSPoint(x: 7 * u, y: bot))
                p.move(to: NSPoint(x: cx, y: top)); p.line(to: NSPoint(x: 23 * u, y: bot))
                p.move(to: NSPoint(x: 10 * u, y: 15 * u)); p.line(to: NSPoint(x: 20 * u, y: 15 * u))
                p.move(to: NSPoint(x: 9 * u, y: bot)); p.line(to: NSPoint(x: 21 * u, y: bot))
                p.stroke()
                // Radio waves above the mast (flipped: angles go clockwise).
                for (r, a0, a1) in [(6 * u, 200.0, 340.0), (11 * u, 205.0, 335.0)] {
                    let arc = NSBezierPath()
                    arc.lineWidth = p.lineWidth
                    arc.lineCapStyle = .round
                    arc.appendArc(withCenter: NSPoint(x: cx, y: top), radius: r,
                                  startAngle: CGFloat(a0), endAngle: CGFloat(a1), clockwise: false)
                    arc.stroke()
                }
            }
            return true
        }
    }

    /// Frame of the list and detail areas: rounded, white.
    static func frame(_ v: NSView) {
        v.wantsLayer = true
        v.layer?.cornerRadius = 18
        v.layer?.borderWidth = 1.5
        v.layer?.borderColor = NSColor.white.cgColor
        v.layer?.backgroundColor = background.cgColor
        v.layer?.masksToBounds = true
    }

    static func ecc(_ c: DSCCall) -> String {
        c.isVerified ? "OK" : (c.eccUnknown ? "not verifiable" : "WRONG")
    }
}

/// One call as a panel, as on the radio: the category band on the left,
/// then origin → destination, what the call says, and the reception data
/// with the time.
final class DSCCallCardView: NSView {
    var entry: DSCEntry { didSet { needsDisplay = true } }
    var isSelected = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?

    init(entry: DSCEntry) {
        self.entry = entry
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("built in code") }

    override var isFlipped: Bool { true }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        let c = entry.call
        let cc = DSCStyle.color(c.category)
        let distress = c.category == .distress
        let r = bounds.insetBy(dx: 1, dy: 1)
        let shape = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        (isSelected ? DSCStyle.panelSelected : DSCStyle.panel).setFill()
        shape.fill()

        // Category band
        let bw: CGFloat = 78
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        cc.setFill()
        NSRect(x: r.minX, y: r.minY, width: bw, height: r.height).fill()
        NSGraphicsContext.restoreGraphicsState()
        let tc: NSColor = DSCStyle.darkText(c.category) ? NSColor(white: 0.08, alpha: 1) : .white
        draw(c.categoryName, font: .boldSystemFont(ofSize: 11), color: tc,
             in: NSRect(x: r.minX + 2, y: r.midY - 16, width: bw - 4, height: 15), align: .center)
        draw("#\(c.id)", font: .systemFont(ofSize: 11), color: tc,
             in: NSRect(x: r.minX + 2, y: r.midY + 1, width: bw - 4, height: 15), align: .center)

        // Border over everything
        let border = isSelected ? DSCStyle.select : (distress ? DSCStyle.color(.distress) : DSCStyle.line)
        border.setStroke()
        shape.lineWidth = isSelected || distress ? 2.5 : 1
        shape.stroke()

        let x = r.minX + bw + 10
        let right = r.maxX - 10

        // Line 1: from → to
        let half = (right - x - 34) / 2
        drawStation(c.fromKind, id: c.fromID, where: c.fromWhere, x: x, y: r.minY + 6, width: half)
        drawArrow(x: x + half + 7, y: r.minY + 15, length: 20)
        drawStation(c.toKind, id: c.toID, where: c.toWhere, x: x + half + 34, y: r.minY + 6, width: right - (x + half + 34))

        // Line 3: reception data, reply link, time
        let ly = r.maxY - 18
        let time = DSCStyle.time(c.time)
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let tw = width(time, timeFont)
        draw(time, font: timeFont, color: DSCStyle.text, in: NSRect(x: right - tw, y: ly, width: tw, height: 14), align: .left)
        var limit = right - tw - 10
        var link = ""
        if let n = entry.replyTo { link = "reply to #\(n)" } else if let n = entry.answeredBy { link = "answered by #\(n)" }
        if !link.isEmpty {
            let f = NSFont.systemFont(ofSize: 11)
            let lw = width(link, f)
            draw(link, font: f, color: DSCStyle.ok, in: NSRect(x: limit - lw, y: ly, width: lw, height: 14), align: .left)
            limit -= lw + 10
        }
        let tech = "\(DSCStyle.khz(c.channelHz)) kHz – ECC \(DSCStyle.ecc(c)) – quality \(c.quality)%"
        draw(tech, font: .systemFont(ofSize: 11), color: DSCStyle.sub, in: NSRect(x: x, y: ly, width: limit - x, height: 14), align: .left)

        // Line 2: what it says
        let top = r.minY + 26
        draw(c.summary, font: .systemFont(ofSize: 13), color: DSCStyle.text,
             in: NSRect(x: x, y: top + (ly - top - 17) / 2, width: right - x, height: 17), align: .left)
    }

    private func drawStation(_ k: DSCCall.Kind, id: String, where w: String, x: CGFloat, y: CGFloat, width: CGFloat) {
        var cx = x
        let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        if !DSCStyle.hasStation(k) {
            let t = id
            let tw = min(self.width(t, font), width)
            draw(t, font: font, color: DSCStyle.text, in: NSRect(x: cx, y: y, width: tw, height: 18), align: .left)
            cx += tw + 6
        } else {
            if let img = DSCStyle.icon(k, scale: 5, color: DSCStyle.text) {
                img.draw(in: NSRect(x: cx, y: y + 3, width: img.size.width, height: img.size.height), from: .zero,
                         operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                cx += img.size.width + 5
            }
            let flag = DSCStations.flag(of: id)
            if !flag.isEmpty {
                draw(flag, font: .systemFont(ofSize: 13), color: DSCStyle.text, in: NSRect(x: cx, y: y, width: 20, height: 18), align: .left)
                cx += 21
            }
            let name = DSCStyle.name(id) ?? id
            let tw = min(self.width(name, font), x + width - cx)
            draw(name, font: font, color: DSCStyle.text, in: NSRect(x: cx, y: y, width: tw, height: 18), align: .left)
            cx += tw + 6
        }
        let wh = DSCStyle.whereText(w)
        if !wh.isEmpty, x + width - cx > 30 {
            draw(wh, font: .systemFont(ofSize: 11), color: DSCStyle.sub,
                 in: NSRect(x: cx, y: y + 3, width: x + width - cx, height: 14), align: .left)
        }
    }

    private func drawArrow(x: CGFloat, y: CGFloat, length: CGFloat) {
        DSCStyle.text.set()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: x, y: y))
        p.line(to: NSPoint(x: x + length - 6, y: y))
        p.lineWidth = 2
        p.stroke()
        let t = NSBezierPath()
        t.move(to: NSPoint(x: x + length - 7, y: y - 5))
        t.line(to: NSPoint(x: x + length, y: y))
        t.line(to: NSPoint(x: x + length - 7, y: y + 5))
        t.close()
        t.fill()
    }

    private func width(_ s: String, _ f: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: f]).width)
    }

    private func draw(_ s: String, font: NSFont, color: NSColor, in rect: NSRect, align: NSTextAlignment) {
        guard rect.width > 4 else { return }
        let ps = NSMutableParagraphStyle()
        ps.alignment = align
        ps.lineBreakMode = .byTruncatingTail
        (s as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: [.font: font, .foregroundColor: color, .paragraphStyle: ps])
    }
}

/// The calls, newest on top, one panel each, in a scroll view built in
/// code inside a container of the XIB. Click a panel to select it.
///
/// No panel is ever cut: as many whole panels as fit (at least
/// `minCardHeight` tall) share the height exactly, and scrolling stops on
/// whole panels.
@MainActor
final class DSCCallList {
    var onSelect: ((DSCEntry?) -> Void)?
    static let minCardHeight: CGFloat = 80
    static let gap: CGFloat = 4
    /// A wide list (a large window): side by side columns, each at least
    /// this wide, at most `maxColumns`.
    static let minColumnWidth: CGFloat = 480
    static let maxColumns = 3

    private let scrollView = SnapScrollView()
    private var frameObserver: NSObjectProtocol?
    /// Height of a panel now: the visible height shared by whole panels.
    private var cardHeight = DSCCallList.minCardHeight
    private let document = FlippedView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private var cards: [DSCCallCardView] = []      // newest first
    private(set) var selectedID: Int?

    func install(in container: NSView) {
        DSCStyle.frame(container)
        scrollView.frame = container.bounds.insetBy(dx: 5, dy: 5)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = document
        scrollView.appearance = NSAppearance(named: .darkAqua)
        scrollView.verticalScrollElasticity = .none
        container.addSubview(scrollView)
        scrollView.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                               object: scrollView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layOut() }
        }
        emptyLabel.textColor = DSCStyle.sub
        emptyLabel.alignment = .center
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.frame = NSRect(x: 0, y: container.bounds.midY - 10, width: container.bounds.width, height: 20)
        emptyLabel.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        container.addSubview(emptyLabel)
        layOut()
    }

    /// Shown while there are no calls.
    var emptyText = "" { didSet { updateEmpty() } }

    /// Which calls are shown, as the radio's filter button. Distress and
    /// urgency calls pass every filter.
    enum Filter: Int, CaseIterable {
        case all, ignoreUnknown, verified, emergency
        var title: String {
            switch self {
            case .all: return "Show all calls"
            case .ignoreUnknown: return "Ignore unknown"
            case .verified: return "Show only verified"
            case .emergency: return "Show only emergency"
            }
        }
    }

    var filter: Filter = .all { didSet { if filter != oldValue { layOut(); reselect() } } }

    func passes(_ c: DSCCall) -> Bool {
        let emergency = c.category == .distress || c.category == .urgency
        switch filter {
        case .all: return true
        case .ignoreUnknown:
            // Unknown category, or a station whose MMSI was only partly received.
            func incomplete(_ k: DSCCall.Kind, _ id: String) -> Bool {
                k != .allShips && k != .area && (id.isEmpty || id.contains("?"))
            }
            return emergency || (c.category != .unknown && !incomplete(c.fromKind, c.fromID) && !incomplete(c.toKind, c.toID))
        case .verified: return emergency || c.isVerified
        case .emergency: return emergency
        }
    }

    private func updateEmpty() {
        let shown = cards.contains { !$0.isHidden }
        emptyLabel.isHidden = shown
        emptyLabel.stringValue = cards.isEmpty ? emptyText : emptyText.replacingOccurrences(of: "no calls yet", with: "no calls pass the filter")
    }

    /// The selection hidden by the filter: the newest shown instead.
    private func reselect() {
        if let id = selectedID, cards.contains(where: { $0.entry.call.id == id && !$0.isHidden }) { return }
        if let first = cards.first(where: { !$0.isHidden }) { select(first.entry.call.id) } else {
            selectedID = nil
            onSelect?(nil)
        }
    }

    var entries: [DSCEntry] { cards.map(\.entry) }

    func add(_ e: DSCEntry) {
        let card = DSCCallCardView(entry: e)
        let id = e.call.id
        card.onClick = { [weak self] in self?.select(id) }
        cards.insert(card, at: 0)
        document.addSubview(card)
        let previousNewest = cards.dropFirst().first { !$0.isHidden }?.entry.call.id
        layOut()
        // The newest shown is selected unless another one was chosen.
        if !card.isHidden, selectedID == nil || selectedID == previousNewest {
            select(id)
        }
    }

    /// An entry changed (a reply link).
    func update(_ e: DSCEntry) {
        guard let card = cards.first(where: { $0.entry.call.id == e.call.id }) else { return }
        card.entry = e
        if selectedID == e.call.id { onSelect?(e) }
    }

    func clear() {
        cards.forEach { $0.removeFromSuperview() }
        cards = []
        selectedID = nil
        layOut()
        onSelect?(nil)
    }

    func select(_ id: Int) {
        selectedID = id
        for c in cards { c.isSelected = c.entry.call.id == id }
        onSelect?(cards.first { $0.entry.call.id == id }?.entry)
    }

    private func layOut() {
        let w = scrollView.contentSize.width
        let visible = scrollView.contentSize.height
        // As many whole panels as fit, sharing the height exactly.
        let fit = max(1, Int(((visible + Self.gap) / (Self.minCardHeight + Self.gap)).rounded(.down)))
        cardHeight = (visible - Self.gap * CGFloat(fit - 1)) / CGFloat(fit)
        let step = cardHeight + Self.gap
        // Columns: newest first, left to right, then the next row.
        let columns = max(1, min(Self.maxColumns, Int((w + Self.gap) / (Self.minColumnWidth + Self.gap))))
        let cw = ((w - Self.gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        var k = 0
        for c in cards {
            c.isHidden = !passes(c.entry.call)
            guard !c.isHidden else { continue }
            let col = k % columns, row = k / columns
            let x = col == columns - 1 ? w - cw : CGFloat(col) * (cw + Self.gap)
            c.frame = NSRect(x: x, y: CGFloat(row) * step, width: cw, height: cardHeight)
            c.autoresizingMask = columns == 1 ? [.width] : []
            k += 1
        }
        let rows = (k + columns - 1) / columns
        let y = CGFloat(rows) * step
        // Scrolled by whole panels: the last one ends at the bottom edge.
        document.frame = NSRect(x: 0, y: 0, width: w, height: max(y - Self.gap, visible))
        document.autoresizingMask = [.width]
        scrollView.step = step
        scrollView.snap(animated: false)
        updateEmpty()
    }

    /// Stops scrolling on whole panels: a mouse wheel moves one panel at a
    /// time; a trackpad scrolls freely and settles on the nearest panel
    /// when the fingers (and the momentum) stop.
    private final class SnapScrollView: NSScrollView {
        var step: CGFloat = 0
        private var momentum = false
        private var pendingSnap: DispatchWorkItem?

        override func scrollWheel(with event: NSEvent) {
            guard step > 0 else { return super.scrollWheel(with: event) }
            if event.phase.isEmpty && event.momentumPhase.isEmpty {
                // A mouse wheel: one panel per notch.
                guard event.scrollingDeltaY != 0 else { return }
                move(to: contentView.bounds.origin.y + (event.scrollingDeltaY > 0 ? -step : step))
                return
            }
            super.scrollWheel(with: event)
            if event.momentumPhase.contains(.began) { momentum = true; pendingSnap?.cancel() }
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                momentum = false
                snap(animated: true)
            } else if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                // Snap unless momentum follows.
                momentum = false
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !self.momentum else { return }
                    self.snap(animated: true)
                }
                pendingSnap = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
            }
        }

        /// To the nearest whole panel.
        func snap(animated: Bool) {
            guard step > 0 else { return }
            move(to: (contentView.bounds.origin.y / step).rounded() * step, animated: animated)
        }

        private func move(to y: CGFloat, animated: Bool = true) {
            guard let doc = documentView else { return }
            let maxY = max(0, doc.frame.height - contentView.bounds.height)
            let target = NSPoint(x: 0, y: min(max(0, y), maxY))
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.15
                    contentView.animator().setBoundsOrigin(target)
                } completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.reflectScrolledClipView(self.contentView)
                    }
                }
            } else {
                contentView.setBoundsOrigin(target)
                reflectScrolledClipView(contentView)
            }
        }
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}

/// The selected call in full, as the radio's detail card: the two
/// stations (with links to VesselFinder, opened in a sheet), what the call
/// means, every field.
@MainActor
final class DSCDetailView: NSObject, NSTextViewDelegate {
    static let iconColumn: CGFloat = 44
    static let flagColumn: CGFloat = 70
    static let nameColumn: CGFloat = 94

    private let scrollView = NSScrollView()
    private let textView = NSTextView()

    func install(in container: NSView) {
        DSCStyle.frame(container)
        container.layer?.backgroundColor = DSCStyle.panel.cgColor
        scrollView.frame = container.bounds.insetBy(dx: 3, dy: 3)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = DSCStyle.panel
        scrollView.appearance = NSAppearance(named: .darkAqua)
        textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        textView.autoresizingMask = [.width]
        textView.isEditable = false
        textView.isSelectable = true
        textView.delegate = self
        textView.drawsBackground = true
        textView.backgroundColor = DSCStyle.panel
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.linkTextAttributes = [.foregroundColor: DSCStyle.select, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                       .cursor: NSCursor.pointingHand]
        scrollView.documentView = textView
        container.addSubview(scrollView)
        show(nil)
    }

    /// Links (VesselFinder) in a sheet over the window, not the browser.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        guard let url, let w = textView.window else { return false }
        WebSheetController.show(url, over: w)
        return true
    }

    func show(_ e: DSCEntry?) {
        guard let e else {
            textView.textStorage?.setAttributedString(NSAttributedString(
                string: "Click a call to see it in full.",
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: DSCStyle.sub]))
            return
        }
        let c = e.call
        let cc = DSCStyle.color(c.category)
        let out = NSMutableAttributedString()
        func add(_ s: String, _ font: NSFont = .systemFont(ofSize: 13), _ color: NSColor = DSCStyle.text, link: URL? = nil) {
            var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if let link { a[.link] = link }
            out.append(NSAttributedString(string: s, attributes: a))
        }

        // Header
        add(" \(c.categoryName) ", .boldSystemFont(ofSize: 13), DSCStyle.darkText(c.category) ? .black : .white)
        out.addAttribute(.backgroundColor, value: cc, range: NSRange(location: 0, length: out.length))
        add("  #\(c.id)  \(c.formatName)   \(DSCStyle.time(c.time)) UTC\n\n", .systemFont(ofSize: 13, weight: .medium))

        // The two stations, in columns: label, icon, flag, name; the
        // second line under the name.
        let columns = NSMutableParagraphStyle()
        columns.tabStops = [NSTextTab(textAlignment: .left, location: Self.iconColumn),
                            NSTextTab(textAlignment: .left, location: Self.flagColumn),
                            NSTextTab(textAlignment: .left, location: Self.nameColumn)]
        columns.headIndent = Self.nameColumn
        columns.paragraphSpacingBefore = 4
        for (label, kind, id, wh) in [("FROM", c.fromKind, c.fromID, c.fromWhere), ("TO", c.toKind, c.toID, c.toWhere)] {
            let lineStart = out.length
            add(label, .systemFont(ofSize: 11, weight: .semibold), DSCStyle.sub)
            add("\t")
            if let img = DSCStyle.icon(kind, scale: 6, color: DSCStyle.text) {
                let a = NSTextAttachment()
                a.image = img
                a.bounds = NSRect(x: 0, y: -1, width: img.size.width, height: img.size.height)
                out.append(NSAttributedString(attachment: a))
            }
            add("\t")
            let station = DSCStations.lookup(id)
            if DSCStyle.hasStation(kind) { add(DSCStations.flag(of: id), .systemFont(ofSize: 15)) }
            add("\t")
            add(station?.name ?? id, .systemFont(ofSize: 15, weight: .semibold))
            var sub = [String]()
            if station != nil { sub.append(id) }
            if !wh.isEmpty { sub.append(wh) }
            if let s = station {
                let more = [s.type, s.callSign].filter { !$0.isEmpty }.joined(separator: ", ")
                if !more.isEmpty { sub.append(more) }
            }
            add("\n\t\t\t" + sub.joined(separator: " – "), .systemFont(ofSize: 12), DSCStyle.sub)
            if DSCStyle.hasStation(kind), id.count == 9, !id.contains("?"), id.first != "0",
               let url = URL(string: "https://vesselfinder.com/vessels/details/\(id)") {
                add("   ")
                add("VesselFinder", .systemFont(ofSize: 12), DSCStyle.select, link: url)
            }
            add("\n")
            out.addAttribute(.paragraphStyle, value: columns, range: NSRange(location: lineStart, length: out.length - lineStart))
        }

        // What it means: upper case, station names in the category colour
        let fromName = DSCStyle.name(c.fromID), toName = DSCStyle.name(c.toID)
        let disName = c.distressID.isEmpty ? nil : DSCStyle.name(c.distressID)
        var meaning = c.explanation(fromName: fromName, toName: toName, distressName: disName)
        if let n = e.replyTo { meaning += " This answers call #\(n)." } else if let n = e.answeredBy { meaning += " Call #\(n) answers it." }
        let up = meaning.uppercased()
        let start = out.length + 1
        add("\n" + up + "\n\n", .systemFont(ofSize: 14, weight: .medium))
        for n in [fromName ?? c.fromID, toName ?? c.toID, disName ?? c.distressID] where n.count > 2 {
            var search = (up as NSString).range(of: n.uppercased())
            while search.location != NSNotFound {
                out.addAttribute(.foregroundColor, value: cc, range: NSRange(location: start + search.location, length: search.length))
                let next = search.location + search.length
                search = (up as NSString).range(of: n.uppercased(), range: NSRange(location: next, length: (up as NSString).length - next))
            }
        }

        // Fields, then reception data
        var fields = c.fields.map { ($0.key, $0.value, $0.highlight) }
        if let n = e.replyTo { fields.append(("Reply to", "#\(n)", .ok)) }
        if let n = e.answeredBy { fields.append(("Answered by", "#\(n)", .ok)) }
        fields.append(("Received on", "\(DSCStyle.khz(c.channelHz)) kHz", .none))
        fields.append(("Quality", "\(c.quality)% (\(c.rawValid)/\(c.rawTotal)) – \(c.repaired) repaired", .none))
        fields.append(("Audio centre", "\(Int(c.audioCentre.rounded())) Hz", .none))
        for (k, v, hl) in fields {
            add("\(k)  ", .systemFont(ofSize: 12), DSCStyle.sub)
            add("\(v)\n", .systemFont(ofSize: 12, weight: .medium), hl == .ok ? DSCStyle.ok : hl == .bad ? DSCStyle.bad : DSCStyle.text)
        }
        textView.textStorage?.setAttributedString(out)
        textView.scrollToBeginningOfDocument(nil)
    }
}
