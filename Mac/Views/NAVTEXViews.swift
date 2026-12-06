import AppKit
import X6100Kit

/// Colours and helpers of the NAVTEX views: the firmware's
/// (dialog_navtex_bul.inc), the same as DSC.
enum NAVTEXStyle {
    static func rgb(_ v: UInt32) -> NSColor { DSCStyle.rgb(v) }
    static let panel = DSCStyle.panel
    static let panelSelected = DSCStyle.panelSelected
    static let line = DSCStyle.line
    static let text = DSCStyle.text
    static let sub = DSCStyle.sub
    static let select = DSCStyle.select
    static let ok = rgb(0x3aaa6e)
    static let warn = rgb(0xe2b028)
    static let bad = rgb(0xe04848)
    static let sitor = rgb(0x8a5cd0)

    // Characters of the text
    static let guessed = rgb(0xe2b028)
    static let lost = rgb(0xff5a5a)
    static let position = rgb(0x6ad0ff)
    static let repaired = rgb(0x5ee08a)

    static let ice: UInt32 = 0x5ab4d8

    static func subjectRGB(_ b2: Character?) -> UInt32 {
        switch b2 {
        case "D": return 0xcd3030                  // SAR, piracy
        case "B": return 0xe04848                  // meteorological warning
        case "A", "L": return 0xe88014             // navigational warning
        case "E": return 0x3a78c0                  // forecast
        case "C": return ice                       // ice
        case "Z", "T", nil: return 0x5a6672        // nothing / test
        default: return 0x46688c
        }
    }

    /// Side bar / subject block of a bulletin.
    static func color(_ it: NAVTEXStore.Item) -> NSColor {
        it.isSITOR ? sitor : rgb(subjectRGB(it.b2))
    }

    static func darkText(_ it: NAVTEXStore.Item) -> Bool { !it.isSITOR && subjectRGB(it.b2) == ice }

    static func subject(_ it: NAVTEXStore.Item, startLost: String) -> String {
        it.subject.isEmpty ? startLost : it.subject
    }

    static func level(_ l: NAVTEXBulletin.Level) -> (String, NSColor) {
        switch l {
        case .ok: return ("OK", ok)
        case .damaged: return ("DAMAGED", warn)
        case .unreadable: return ("UNREADABLE", bad)
        }
    }

    /// "12 Oct 23:20" (UTC)
    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "dd MMM HH:mm"
        return f.string(from: d)
    }

    static var textFont: NSFont { .systemFont(ofSize: 14) }

    static func width(_ s: String, _ f: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: f]).width)
    }

    @discardableResult
    static func draw(_ s: String, font: NSFont, color: NSColor, in rect: NSRect, align: NSTextAlignment = .left) -> CGFloat {
        guard rect.width > 4 else { return 0 }
        let ps = NSMutableParagraphStyle()
        ps.alignment = align
        ps.lineBreakMode = .byTruncatingTail
        (s as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: [.font: font, .foregroundColor: color, .paragraphStyle: ps])
        return min(width(s, font), rect.width)
    }

    /// The quality pill "OK 97%" ending at `right`; its left edge.
    static func pill(_ it: NAVTEXStore.Item, right: CGFloat, y: CGFloat, font: NSFont) -> CGFloat {
        let (name, c) = level(it.level)
        let t = "\(name) \(it.quality)%"
        let w = width(t, font) + 16, h = ceil(font.ascender - font.descender) + 4
        c.setFill()
        NSBezierPath(roundedRect: NSRect(x: right - w, y: y, width: w, height: h), xRadius: h / 2, yRadius: h / 2).fill()
        draw(t, font: font, color: c == warn ? NSColor(white: 0.08, alpha: 1) : .white,
             in: NSRect(x: right - w + 8, y: y + 2, width: w - 16, height: h), align: .center)
        return right - w
    }

    /// The text with the radio's colours: uncertain, lost, positions,
    /// digits put back.
    static func body(_ b: NAVTEXBulletin, font: NSFont = textFont) -> NSAttributedString {
        let (text, marks) = b.marked
        let out = NSMutableAttributedString()
        guard !text.isEmpty else {
            return NSAttributedString(string: "(no text)", attributes: [.font: font, .foregroundColor: sub])
        }
        var i = 0
        while i < text.count {
            let m = marks[i]
            var j = i
            while j < text.count && marks[j] == m { j += 1 }
            let color: NSColor
            switch m {
            case .plain: color = Self.text
            case .guessed: color = guessed
            case .lost: color = lost
            case .position: color = position
            case .repaired: color = repaired
            }
            out.append(NSAttributedString(string: String(decoding: text[i..<j], as: UTF8.self),
                                          attributes: [.font: font, .foregroundColor: color]))
            i = j
        }
        return out
    }

    static func frame(_ v: NSView) { DSCStyle.frame(v) }
}

/// One bulletin of the list, as the radio's card: the subject bar, code,
/// subject and time; the first two lines of the message; station, copies
/// and the quality pill.
final class NAVTEXCardView: NSView {
    var item: NAVTEXStore.Item { didSet { needsDisplay = true } }
    var isSelected = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?

    init(item: NAVTEXStore.Item) {
        self.item = item
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("built in code") }

    override var isFlipped: Bool { true }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func menu(for event: NSEvent) -> NSMenu? {
        onClick?()
        return menuProvider?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let it = item
        let r = bounds.insetBy(dx: 1, dy: 1)
        let shape = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        (isSelected ? NAVTEXStyle.panelSelected : NAVTEXStyle.panel).setFill()
        shape.fill()
        let sc = NAVTEXStyle.color(it)
        sc.setFill()
        NSBezierPath(roundedRect: NSRect(x: r.minX + (isSelected ? 3 : 1), y: r.minY + 8, width: 9, height: r.height - 16),
                     xRadius: 2, yRadius: 2).fill()
        (isSelected ? NAVTEXStyle.select : NAVTEXStyle.line).setStroke()
        shape.lineWidth = isSelected ? 2.5 : 1
        shape.stroke()

        let x = r.minX + 20, right = r.maxX - 10
        // 1: code, subject, time
        let codeFont = NSFont.systemFont(ofSize: 15, weight: .bold)
        let cw = NAVTEXStyle.draw(it.code, font: codeFont, color: NAVTEXStyle.text,
                                  in: NSRect(x: x, y: r.minY + 6, width: 70, height: 19))
        let tf = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let ts = NAVTEXStyle.time(it.lastRX)
        let tw = NAVTEXStyle.width(ts, tf)
        NAVTEXStyle.draw(ts, font: tf, color: NAVTEXStyle.sub, in: NSRect(x: right - tw, y: r.minY + 9, width: tw, height: 14))
        let known = it.b2 != nil || it.isSITOR
        NAVTEXStyle.draw(NAVTEXStyle.subject(it, startLost: "Start lost"), font: .systemFont(ofSize: 13, weight: .medium),
                         color: known ? sc : NAVTEXStyle.warn,
                         in: NSRect(x: x + cw + 10, y: r.minY + 8, width: right - tw - 12 - (x + cw + 10), height: 17))
        // 2, 3: the message
        NAVTEXStyle.draw(it.title.isEmpty ? "(no text)" : it.title, font: .systemFont(ofSize: 13), color: NAVTEXStyle.text,
                         in: NSRect(x: x, y: r.minY + 29, width: right - x, height: 17))
        NAVTEXStyle.draw(it.title2, font: .systemFont(ofSize: 12), color: NAVTEXStyle.sub,
                         in: NSRect(x: x, y: r.minY + 47, width: right - x, height: 16))
        // 4: station, copies, quality
        let pf = NSFont.systemFont(ofSize: 11, weight: .medium)
        let px = NAVTEXStyle.pill(it, right: right, y: r.maxY - 23, font: pf)
        var info = it.station
        if it.receptions > 1 { info += (info.isEmpty ? "" : "  ") + "x\(it.receptions)" }
        if it.lostTail { info += (info.isEmpty ? "" : "  ") + "end lost" }
        NAVTEXStyle.draw(info, font: .systemFont(ofSize: 12), color: NAVTEXStyle.sub,
                         in: NSRect(x: x, y: r.maxY - 22, width: px - x - 10, height: 16))
    }
}

/// The bulletins, newest on top, one card each, in a scroll view built in
/// code inside a container of the XIB. Click a card to open it.
@MainActor
final class NAVTEXBulletinList {
    var onOpen: ((NAVTEXStore.Item) -> Void)?
    var menuProvider: ((NAVTEXStore.Item) -> NSMenu?)?
    static let cardHeight: CGFloat = 92
    static let gap: CGFloat = 4
    /// A wide list (a large window): side by side columns, each at least
    /// this wide, at most `maxColumns`.
    static let minColumnWidth: CGFloat = 480
    static let maxColumns = 3

    private let scrollView = NSScrollView()
    private let document = FlippedView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private let footer = NSTextField(labelWithString: "")
    private var cards: [NAVTEXCardView] = []
    private(set) var selected: String?
    private var frameObserver: NSObjectProtocol?

    func install(in container: NSView) {
        NAVTEXStyle.frame(container)
        // The list above a footer line (position, reception).
        scrollView.frame = NSRect(x: 5, y: 22, width: container.bounds.width - 10, height: container.bounds.height - 27)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = document
        scrollView.appearance = NSAppearance(named: .darkAqua)
        container.addSubview(scrollView)
        // The window resized: the cards at the new size (as DSCCallList).
        scrollView.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                               object: scrollView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layOut() }
        }
        footer.font = .systemFont(ofSize: 11)
        footer.textColor = NAVTEXStyle.sub
        footer.frame = NSRect(x: 10, y: 3, width: container.bounds.width - 20, height: 15)
        footer.autoresizingMask = [.width, .maxYMargin]
        container.addSubview(footer)
        emptyLabel.textColor = NAVTEXStyle.sub
        emptyLabel.alignment = .center
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.frame = NSRect(x: 0, y: container.bounds.midY - 10, width: container.bounds.width, height: 20)
        emptyLabel.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        container.addSubview(emptyLabel)
        layOut()
    }

    var emptyText = "" { didSet { emptyLabel.stringValue = emptyText } }

    /// Bottom line: a bulletin being received.
    var isReceiving = false { didSet { if isReceiving != oldValue { updateFooter() } } }

    func show(_ items: [NAVTEXStore.Item]) {
        cards.forEach { $0.removeFromSuperview() }
        cards = items.map { it in
            let c = NAVTEXCardView(item: it)
            c.onClick = { [weak self] in self?.open(it.file) }
            c.menuProvider = { [weak self] in self?.menuProvider?(it) }
            c.isSelected = it.file == selected
            document.addSubview(c)
            return c
        }
        layOut()
    }

    func select(_ file: String?) {
        selected = file
        for c in cards { c.isSelected = c.item.file == file }
        if let c = cards.first(where: { $0.item.file == file }) { document.scrollToVisible(c.frame) }
        updateFooter()
    }

    private func open(_ file: String) {
        select(file)
        if let it = cards.first(where: { $0.item.file == file })?.item { onOpen?(it) }
    }

    private func layOut() {
        let w = scrollView.contentSize.width
        // Columns: newest first, left to right, then the next row.
        let columns = max(1, min(Self.maxColumns, Int((w + Self.gap) / (Self.minColumnWidth + Self.gap))))
        let cw = ((w - Self.gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        for (k, c) in cards.enumerated() {
            let col = k % columns, row = k / columns
            let x = col == columns - 1 ? w - cw : CGFloat(col) * (cw + Self.gap)
            c.frame = NSRect(x: x, y: CGFloat(row) * (Self.cardHeight + Self.gap), width: cw, height: Self.cardHeight)
            c.autoresizingMask = columns == 1 ? [.width] : []
        }
        let rows = (cards.count + columns - 1) / columns
        let y = CGFloat(rows) * (Self.cardHeight + Self.gap)
        document.frame = NSRect(x: 0, y: 0, width: w, height: max(y - Self.gap, scrollView.contentSize.height))
        document.autoresizingMask = [.width]
        emptyLabel.isHidden = !cards.isEmpty
        updateFooter()
    }

    private func updateFooter() {
        var parts: [String] = []
        if isReceiving { parts.append("Receiving a bulletin…") }
        if !cards.isEmpty {
            let i = cards.firstIndex { $0.item.file == selected }.map { "\($0 + 1) / " } ?? ""
            parts.append("\(i)\(cards.count) bulletins")
        }
        footer.stringValue = parts.joined(separator: "     ")
        footer.textColor = isReceiving ? NAVTEXStyle.select : NAVTEXStyle.sub
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}

/// The header of an open bulletin, as on the radio: the subject block with
/// the code, subject and quality, station and date-time group, reception,
/// and the legend of the colours.
final class NAVTEXHeaderView: NSView {
    var item: NAVTEXStore.Item? { didSet { needsDisplay = true } }
    var position = "" { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let it = item else { return }
        let a = bounds
        let sc = NAVTEXStyle.color(it)
        NAVTEXStyle.panel.setFill()
        NSBezierPath(roundedRect: a.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).fill()
        // Subject block
        let bw: CGFloat = 86
        let block = NSBezierPath(roundedRect: NSRect(x: a.minX, y: a.minY, width: bw, height: a.height), xRadius: 6, yRadius: 6)
        sc.setFill()
        block.fill()
        NSRect(x: a.minX + bw - 8, y: a.minY, width: 8, height: a.height).fill()
        let tc: NSColor = NAVTEXStyle.darkText(it) ? NSColor(white: 0.08, alpha: 1) : .white
        NAVTEXStyle.draw(it.code, font: .systemFont(ofSize: 20, weight: .bold), color: tc,
                         in: NSRect(x: a.minX + 2, y: a.minY + 10, width: bw - 4, height: 26), align: .center)
        NAVTEXStyle.draw(position, font: .systemFont(ofSize: 12), color: tc,
                         in: NSRect(x: a.minX + 2, y: a.minY + 40, width: bw - 4, height: 16), align: .center)
        NAVTEXStyle.line.setStroke()
        NSBezierPath(roundedRect: a.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).stroke()

        let x = a.minX + bw + 12, right = a.maxX - 40   // room for the close button
        // 1: subject, quality
        let pl = NAVTEXStyle.pill(it, right: right, y: a.minY + 6, font: .systemFont(ofSize: 12, weight: .medium))
        NAVTEXStyle.draw(NAVTEXStyle.subject(it, startLost: "Bulletin (start lost)"), font: .systemFont(ofSize: 16, weight: .semibold),
                         color: NAVTEXStyle.text, in: NSRect(x: x, y: a.minY + 5, width: pl - x - 8, height: 21))
        // 2: station, date-time group
        var line = [it.station, it.dtg].filter { !$0.isEmpty }.joined(separator: "   ")
        if line.isEmpty, let b1 = it.b1 { line = "Station \(b1)" }
        NAVTEXStyle.draw(line, font: .systemFont(ofSize: 12), color: NAVTEXStyle.sub,
                         in: NSRect(x: x, y: a.minY + 29, width: a.maxX - 10 - x, height: 16))
        // 3: reception, start / end lost
        var rx = "Received \(NAVTEXStyle.time(it.lastRX)) UTC"
        if it.receptions > 1 { rx += " – \(it.receptions) copies merged" }
        let sf = NSFont.systemFont(ofSize: 12)
        let ex = x + NAVTEXStyle.draw(rx, font: sf, color: NAVTEXStyle.sub, in: NSRect(x: x, y: a.minY + 47, width: 330, height: 16))
        if it.lostHead || it.lostTail {
            let f = it.lostHead && it.lostTail ? "START AND END LOST" : it.lostHead ? "START LOST" : "END LOST"
            NAVTEXStyle.draw(f, font: .systemFont(ofSize: 12, weight: .semibold), color: NAVTEXStyle.warn,
                             in: NSRect(x: ex + 12, y: a.minY + 47, width: 160, height: 16))
        }
        // Legend, bottom right
        var lx = a.maxX - 10
        let lf = NSFont.systemFont(ofSize: 11)
        for (t, c) in [("repaired", NAVTEXStyle.repaired), ("position", NAVTEXStyle.position),
                       ("* lost", NAVTEXStyle.lost), ("uncertain", NAVTEXStyle.guessed)] {
            let w = NAVTEXStyle.width(t, lf)
            NAVTEXStyle.draw(t, font: lf, color: c, in: NSRect(x: lx - w, y: a.maxY - 18, width: w + 2, height: 14))
            lx -= w + 10
        }
    }
}
