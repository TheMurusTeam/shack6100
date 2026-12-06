import UIKit
import ShackCore
import X6100Kit

/// Colours and helpers of the NAVTEX views: the firmware's
/// (dialog_navtex_bul.inc), the same as DSC; as the Mac's NAVTEXStyle.
enum NAVTEXStyle {
    static func rgb(_ v: UInt32) -> UIColor { DSCStyle.rgb(v) }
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
    static func color(_ it: NAVTEXStore.Item) -> UIColor {
        it.isSITOR ? sitor : rgb(subjectRGB(it.b2))
    }

    static func darkText(_ it: NAVTEXStore.Item) -> Bool { !it.isSITOR && subjectRGB(it.b2) == ice }

    static func subject(_ it: NAVTEXStore.Item, startLost: String) -> String {
        it.subject.isEmpty ? startLost : it.subject
    }

    static func level(_ l: NAVTEXBulletin.Level) -> (String, UIColor) {
        switch l {
        case .ok: return ("OK", ok)
        case .damaged: return ("DAMAGED", warn)
        case .unreadable: return ("UNREADABLE", bad)
        }
    }

    private static let utc: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "dd MMM HH:mm"
        return f
    }()

    /// "12 Oct 23:20" (UTC)
    static func time(_ d: Date) -> String { utc.string(from: d) }

    static var textFont: UIFont { .monospacedSystemFont(ofSize: 14, weight: .regular) }
    static var bodyFont: UIFont { .systemFont(ofSize: 15) }

    static func width(_ s: String, _ f: UIFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: f]).width)
    }

    @discardableResult
    static func draw(_ s: String, font: UIFont, color: UIColor, in rect: CGRect, align: NSTextAlignment = .left) -> CGFloat {
        guard rect.width > 4 else { return 0 }
        let ps = NSMutableParagraphStyle()
        ps.alignment = align
        ps.lineBreakMode = .byTruncatingTail
        (s as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: [.font: font, .foregroundColor: color, .paragraphStyle: ps], context: nil)
        return min(width(s, font), rect.width)
    }

    /// The quality pill "OK 97%" ending at `right`; its left edge.
    static func pill(_ it: NAVTEXStore.Item, right: CGFloat, y: CGFloat, font: UIFont) -> CGFloat {
        let (name, c) = level(it.level)
        let t = "\(name) \(it.quality)%"
        let w = width(t, font) + 16, h = ceil(font.ascender - font.descender) + 4
        c.setFill()
        UIBezierPath(roundedRect: CGRect(x: right - w, y: y, width: w, height: h), cornerRadius: h / 2).fill()
        draw(t, font: font, color: c == warn ? UIColor(white: 0.08, alpha: 1) : .white,
             in: CGRect(x: right - w + 8, y: y + 2, width: w - 16, height: h), align: .center)
        return right - w
    }

    /// The text with the radio's colours: uncertain, lost, positions,
    /// digits put back.
    static func body(_ b: NAVTEXBulletin, font: UIFont = bodyFont) -> NSAttributedString {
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
            let color: UIColor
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

    static func frame(_ v: UIView) { DSCStyle.frame(v) }
}

/// One bulletin of the grid, as the radio's card: the subject bar, code,
/// subject and time; the first two lines of the message; station, copies
/// and the quality pill.
final class NAVTEXCardView: UIView {
    var item: NAVTEXStore.Item? { didSet { setNeedsDisplay() } }
    var isSelected = false { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("Built in code") }

    override func draw(_ rect: CGRect) {
        guard let it = item else { return }
        let r = bounds.insetBy(dx: 1, dy: 1)
        let shape = UIBezierPath(roundedRect: r, cornerRadius: 6)
        (isSelected ? NAVTEXStyle.panelSelected : NAVTEXStyle.panel).setFill()
        shape.fill()
        let sc = NAVTEXStyle.color(it)
        sc.setFill()
        UIBezierPath(roundedRect: CGRect(x: r.minX + (isSelected ? 3 : 1), y: r.minY + 8, width: 9, height: r.height - 16),
                     cornerRadius: 2).fill()
        (isSelected ? NAVTEXStyle.select : NAVTEXStyle.line).setStroke()
        shape.lineWidth = isSelected ? 2.5 : 1
        shape.stroke()

        let x = r.minX + 20, right = r.maxX - 10
        // 1: code, subject, time
        let codeFont = UIFont.systemFont(ofSize: 16, weight: .bold)
        let cw = NAVTEXStyle.draw(it.code, font: codeFont, color: NAVTEXStyle.text,
                                  in: CGRect(x: x, y: r.minY + 7, width: 70, height: 20))
        let tf = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let ts = NAVTEXStyle.time(it.lastRX)
        let tw = NAVTEXStyle.width(ts, tf)
        NAVTEXStyle.draw(ts, font: tf, color: NAVTEXStyle.sub, in: CGRect(x: right - tw, y: r.minY + 10, width: tw, height: 15))
        let known = it.b2 != nil || it.isSITOR
        NAVTEXStyle.draw(NAVTEXStyle.subject(it, startLost: "Start lost"), font: .systemFont(ofSize: 14, weight: .medium),
                         color: known ? sc : NAVTEXStyle.warn,
                         in: CGRect(x: x + cw + 10, y: r.minY + 9, width: right - tw - 12 - (x + cw + 10), height: 18))
        // 2, 3: the message, in the middle of what is left
        let lineH: CGFloat = 19
        let bottom = r.maxY - 28
        let midTop = r.minY + 32 + max(0, (bottom - (r.minY + 32) - 2 * lineH) / 2)
        NAVTEXStyle.draw(it.title.isEmpty ? "(no text)" : it.title, font: .systemFont(ofSize: 14), color: NAVTEXStyle.text,
                         in: CGRect(x: x, y: midTop, width: right - x, height: lineH))
        NAVTEXStyle.draw(it.title2, font: .systemFont(ofSize: 13), color: NAVTEXStyle.sub,
                         in: CGRect(x: x, y: midTop + lineH, width: right - x, height: lineH - 1))
        // 4: station, copies, quality
        let pf = UIFont.systemFont(ofSize: 12, weight: .medium)
        let px = NAVTEXStyle.pill(it, right: right, y: r.maxY - 25, font: pf)
        var info = it.station
        if it.receptions > 1 { info += (info.isEmpty ? "" : "  ") + "x\(it.receptions)" }
        if it.lostTail { info += (info.isEmpty ? "" : "  ") + "end lost" }
        NAVTEXStyle.draw(info, font: .systemFont(ofSize: 13), color: NAVTEXStyle.sub,
                         in: CGRect(x: x, y: r.maxY - 24, width: px - x - 10, height: 17))
    }
}

/// The bulletins, newest first, in a grid of `columns` × `rows` whole cards
/// (tap one to open it; touch and hold: share, delete), with a line under
/// it: a bulletin being received, the position in the list. No card is
/// ever cut: scrolling stops on whole rows.
@MainActor
final class NAVTEXBulletinGrid: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    var onOpen: ((NAVTEXStore.Item) -> Void)?
    /// The actions of a card's menu (touch and hold).
    var menuProvider: ((NAVTEXStore.Item) -> UIMenu?)?
    var columns = 2 { didSet { setNeedsLayout() } }
    var rows = 3 { didSet { setNeedsLayout() } }
    static let gap: CGFloat = 6

    var emptyText = "" { didSet { emptyLabel.text = emptyText } }
    /// Bottom line: a bulletin being received.
    var isReceiving = false { didSet { if isReceiving != oldValue { updateFooter() } } }
    private(set) var selected: String?

    private var items: [NAVTEXStore.Item] = []
    private let layout = UICollectionViewFlowLayout()
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let footer = UILabel()
    private let emptyLabel = UILabel()
    private var cardSize = CGSize(width: 100, height: 100)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        backgroundColor = DSCStyle.background
        layout.minimumLineSpacing = Self.gap
        layout.minimumInteritemSpacing = Self.gap
        collection.backgroundColor = .clear
        collection.dataSource = self
        collection.delegate = self
        collection.indicatorStyle = .white
        collection.decelerationRate = .fast
        collection.register(Cell.self, forCellWithReuseIdentifier: "c")
        addSubview(collection)
        footer.font = .systemFont(ofSize: 12)
        footer.textColor = NAVTEXStyle.sub
        addSubview(footer)
        emptyLabel.textColor = NAVTEXStyle.sub
        emptyLabel.textAlignment = .center
        emptyLabel.font = .systemFont(ofSize: 15)
        addSubview(emptyLabel)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 6, footerH: CGFloat = 18
        collection.frame = CGRect(x: inset, y: inset, width: bounds.width - 2 * inset,
                                  height: bounds.height - 2 * inset - footerH)
        footer.frame = CGRect(x: 12, y: bounds.height - footerH - 4, width: bounds.width - 24, height: footerH)
        emptyLabel.frame = bounds.insetBy(dx: 16, dy: 0)
        // Whole cards sharing the space exactly.
        let c = CGFloat(max(columns, 1)), r = CGFloat(max(rows, 1))
        let w = ((collection.bounds.width - Self.gap * (c - 1)) / c).rounded(.down)
        let h = ((collection.bounds.height - Self.gap * (r - 1)) / r).rounded(.down)
        let size = CGSize(width: max(w, 20), height: max(h, 20))
        if size != cardSize {
            cardSize = size
            layout.invalidateLayout()
        }
    }

    func show(_ items: [NAVTEXStore.Item]) {
        self.items = items
        collection.reloadData()
        emptyLabel.isHidden = !items.isEmpty
        updateFooter()
    }

    func select(_ file: String?) {
        selected = file
        collection.reloadData()
        if let i = items.firstIndex(where: { $0.file == file }) {
            collection.layoutIfNeeded()
            collection.scrollToItem(at: IndexPath(item: i, section: 0), at: .centeredVertically, animated: false)
            snap()
        }
        updateFooter()
    }

    private func updateFooter() {
        var parts: [String] = []
        if isReceiving { parts.append("Receiving a bulletin…") }
        if !items.isEmpty {
            let i = items.firstIndex { $0.file == selected }.map { "\($0 + 1) / " } ?? ""
            parts.append("\(i)\(items.count) bulletins")
        }
        footer.text = parts.joined(separator: "     ")
        footer.textColor = isReceiving ? NAVTEXStyle.select : NAVTEXStyle.sub
    }

    // MARK: Scrolling by whole rows

    private var rowStep: CGFloat { cardSize.height + Self.gap }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        let y = (targetContentOffset.pointee.y / rowStep).rounded() * rowStep
        targetContentOffset.pointee.y = min(max(0, y), maxY)
    }

    private func snap() {
        let maxY = max(0, collection.contentSize.height - collection.bounds.height)
        let y = (collection.contentOffset.y / rowStep).rounded() * rowStep
        collection.setContentOffset(CGPoint(x: 0, y: min(max(0, y), maxY)), animated: false)
    }

    // MARK: Collection

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "c", for: indexPath) as! Cell
        let it = items[indexPath.item]
        cell.card.item = it
        cell.card.isSelected = it.file == selected
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize { cardSize }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let it = items[indexPath.item]
        selected = it.file
        collectionView.reloadData()
        updateFooter()
        onOpen?(it)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let ip = indexPaths.first, items.indices.contains(ip.item) else { return nil }
        let it = items[ip.item]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.menuProvider?(it)
        }
    }

    private final class Cell: UICollectionViewCell {
        let card = NAVTEXCardView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            contentView.addSubview(card)
        }

        required init?(coder: NSCoder) { fatalError("Built in code") }

        override func layoutSubviews() {
            super.layoutSubviews()
            card.frame = contentView.bounds
        }
    }
}

/// The header of the open bulletin, as on the radio: the subject block with
/// the code and the position in the list, subject and quality, station and
/// date-time group, reception, and the legend of the colours.
final class NAVTEXHeaderView: UIView {
    /// Its height: the three lines and the legend under them.
    static let height: CGFloat = 96
    var item: NAVTEXStore.Item? { didSet { setNeedsDisplay() } }
    var position = "" { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("Built in code") }

    override func draw(_ rect: CGRect) {
        guard let it = item else { return }
        let a = bounds
        let sc = NAVTEXStyle.color(it)
        NAVTEXStyle.panel.setFill()
        UIBezierPath(roundedRect: a.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 6).fill()
        // Subject block
        let bw: CGFloat = 90
        sc.setFill()
        UIBezierPath(roundedRect: CGRect(x: a.minX, y: a.minY, width: bw, height: a.height), cornerRadius: 6).fill()
        UIBezierPath(rect: CGRect(x: a.minX + bw - 8, y: a.minY, width: 8, height: a.height)).fill()
        let tc: UIColor = NAVTEXStyle.darkText(it) ? UIColor(white: 0.08, alpha: 1) : .white
        NAVTEXStyle.draw(it.code, font: .systemFont(ofSize: 24, weight: .bold), color: tc,
                         in: CGRect(x: a.minX + 2, y: a.minY + 16, width: bw - 4, height: 30), align: .center)
        NAVTEXStyle.draw(position, font: .systemFont(ofSize: 14), color: tc,
                         in: CGRect(x: a.minX + 2, y: a.minY + 50, width: bw - 4, height: 18), align: .center)
        NAVTEXStyle.line.setStroke()
        UIBezierPath(roundedRect: a.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 6).stroke()

        let x = a.minX + bw + 14, right = a.maxX - 12
        // 1: subject, quality
        let pl = NAVTEXStyle.pill(it, right: right, y: a.minY + 9, font: .systemFont(ofSize: 14, weight: .semibold))
        NAVTEXStyle.draw(NAVTEXStyle.subject(it, startLost: "Bulletin (start lost)"), font: .systemFont(ofSize: 18, weight: .semibold),
                         color: NAVTEXStyle.text, in: CGRect(x: x, y: a.minY + 8, width: pl - x - 8, height: 23))
        // 2: station, date-time group
        var line = [it.station, it.dtg].filter { !$0.isEmpty }.joined(separator: "   ")
        if line.isEmpty, let b1 = it.b1 { line = "Station \(b1)" }
        NAVTEXStyle.draw(line, font: .systemFont(ofSize: 14), color: NAVTEXStyle.sub,
                         in: CGRect(x: x, y: a.minY + 34, width: right - x, height: 18))
        // 3: reception, start / end lost
        var rx = "Received \(NAVTEXStyle.time(it.lastRX)) UTC"
        if it.receptions > 1 { rx += " – \(it.receptions) copies merged" }
        let sf = UIFont.systemFont(ofSize: 14)
        let ex = x + NAVTEXStyle.draw(rx, font: sf, color: NAVTEXStyle.sub, in: CGRect(x: x, y: a.minY + 54, width: right - x, height: 18))
        if it.lostHead || it.lostTail {
            let f = it.lostHead && it.lostTail ? "START AND END LOST" : it.lostHead ? "START LOST" : "END LOST"
            NAVTEXStyle.draw(f, font: .systemFont(ofSize: 14, weight: .semibold), color: NAVTEXStyle.warn,
                             in: CGRect(x: ex + 12, y: a.minY + 54, width: right - ex - 12, height: 18))
        }
        // Legend, bottom right
        var lx = right
        let lf = UIFont.systemFont(ofSize: 13)
        for (t, c) in [("repaired", NAVTEXStyle.repaired), ("position", NAVTEXStyle.position),
                       ("* lost", NAVTEXStyle.lost), ("uncertain", NAVTEXStyle.guessed)] {
            let w = NAVTEXStyle.width(t, lf)
            NAVTEXStyle.draw(t, font: lf, color: c, in: CGRect(x: lx - w, y: a.maxY - 22, width: w + 2, height: 17))
            lx -= w + 10
        }
    }
}
