import UIKit
import SafariServices
import ShackCore
import X6100Kit

/// Colours and helpers shared by the DSC views: the firmware's
/// (dialog_dsc.c), as the Mac's DSCStyle.
enum DSCStyle {
    static func rgb(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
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

    static func color(_ c: DSCCall.Category) -> UIColor {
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

    private static let utc: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static func time(_ t: Double) -> String { utc.string(from: Date(timeIntervalSince1970: t)) }

    static func khz(_ hz: Int) -> String {
        let k = Double(hz) / 1000
        return k.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(k))" : String(format: "%.1f", k)
    }

    /// The station's name from the database, nil if unknown or not an MMSI.
    static func name(_ id: String) -> String? { DSCStations.lookup(id)?.name }

    /// "Liberia - ship" → "Liberia ship"
    static func whereText(_ w: String) -> String { w.replacingOccurrences(of: " - ", with: " ") }

    static func hasStation(_ k: DSCCall.Kind) -> Bool { k != .allShips && k != .area && k != .unknown }

    /// The radio's little ship and coast station icons (dialog_dsc.c
    /// icon_ship, icon_coast), `s` tenths of a point per unit: 30 × 22 units.
    static func icon(_ k: DSCCall.Kind, scale s: CGFloat, color: UIColor) -> UIImage? {
        let coast = k == .coast
        let ship = k == .ship || k == .group || k == .sarAircraft || k == .beacon
        guard coast || ship else { return nil }
        let u = s / 10
        return UIGraphicsImageRenderer(size: CGSize(width: 30 * u, height: 22 * u)).image { _ in
            color.set()
            if ship {
                let hull = UIBezierPath()
                hull.move(to: CGPoint(x: 0, y: 12 * u))
                hull.addLine(to: CGPoint(x: 30 * u, y: 12 * u))
                hull.addLine(to: CGPoint(x: 25 * u, y: 20 * u))
                hull.addLine(to: CGPoint(x: 5 * u, y: 20 * u))
                hull.close()
                hull.fill()
                UIBezierPath(roundedRect: CGRect(x: 8 * u, y: 5 * u, width: 12 * u, height: 7 * u), cornerRadius: u).fill()
                UIBezierPath(rect: CGRect(x: 12 * u, y: 0, width: 3 * u, height: 5 * u)).fill()
            } else {
                let cx = 15 * u, top = 4 * u, bot = 22 * u - 1
                let p = UIBezierPath()
                p.lineWidth = max(1.5, 2 * u / 1.2)
                p.lineCapStyle = .round
                p.move(to: CGPoint(x: cx, y: top)); p.addLine(to: CGPoint(x: 7 * u, y: bot))
                p.move(to: CGPoint(x: cx, y: top)); p.addLine(to: CGPoint(x: 23 * u, y: bot))
                p.move(to: CGPoint(x: 10 * u, y: 15 * u)); p.addLine(to: CGPoint(x: 20 * u, y: 15 * u))
                p.move(to: CGPoint(x: 9 * u, y: bot)); p.addLine(to: CGPoint(x: 21 * u, y: bot))
                p.stroke()
                // Radio waves above the mast (y down: angles go clockwise).
                for (r, a0, a1) in [(6 * u, 200.0, 340.0), (11 * u, 205.0, 335.0)] {
                    let arc = UIBezierPath(arcCenter: CGPoint(x: cx, y: top), radius: r,
                                           startAngle: CGFloat(a0) * .pi / 180, endAngle: CGFloat(a1) * .pi / 180,
                                           clockwise: true)
                    arc.lineWidth = p.lineWidth
                    arc.lineCapStyle = .round
                    arc.stroke()
                }
            }
        }
    }

    static func ecc(_ c: DSCCall) -> String {
        c.isVerified ? "OK" : (c.eccUnknown ? "not verifiable" : "WRONG")
    }

    /// Frame of the list and detail areas: rounded, white.
    static func frame(_ v: UIView) {
        v.layer.cornerRadius = 18
        v.layer.cornerCurve = .continuous
        v.layer.borderWidth = 1.5
        v.layer.borderColor = UIColor.white.cgColor
        v.backgroundColor = background
        v.clipsToBounds = true
    }
}

/// One call as a panel, as on the radio (and the Mac): the category band on
/// the left, then origin → destination, what the call says, and the
/// reception data with the time.
final class DSCCallCardView: UIView {
    var entry: DSCEntry? { didSet { setNeedsDisplay() } }
    var isSelected = false { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("Built in code") }

    override func draw(_ rect: CGRect) {
        guard let entry else { return }
        let c = entry.call
        let cc = DSCStyle.color(c.category)
        let distress = c.category == .distress
        let r = bounds.insetBy(dx: 1, dy: 1)
        let shape = UIBezierPath(roundedRect: r, cornerRadius: 6)
        (isSelected ? DSCStyle.panelSelected : DSCStyle.panel).setFill()
        shape.fill()

        // Category band
        let bw: CGFloat = 78
        UIGraphicsGetCurrentContext()?.saveGState()
        shape.addClip()
        cc.setFill()
        UIBezierPath(rect: CGRect(x: r.minX, y: r.minY, width: bw, height: r.height)).fill()
        UIGraphicsGetCurrentContext()?.restoreGState()
        let tc: UIColor = DSCStyle.darkText(c.category) ? UIColor(white: 0.08, alpha: 1) : .white
        draw(c.categoryName, font: .boldSystemFont(ofSize: 12), color: tc,
             in: CGRect(x: r.minX + 2, y: r.midY - 17, width: bw - 4, height: 16), align: .center)
        draw("#\(c.id)", font: .systemFont(ofSize: 12), color: tc,
             in: CGRect(x: r.minX + 2, y: r.midY + 1, width: bw - 4, height: 16), align: .center)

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
        drawArrow(x: x + half + 7, y: r.minY + 16, length: 20)
        drawStation(c.toKind, id: c.toID, where: c.toWhere, x: x + half + 34, y: r.minY + 6, width: right - (x + half + 34))

        // Line 3: reception data, reply link, time
        let ly = r.maxY - 20
        let time = DSCStyle.time(c.time)
        let timeFont = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let tw = width(time, timeFont)
        draw(time, font: timeFont, color: DSCStyle.text, in: CGRect(x: right - tw, y: ly, width: tw, height: 16), align: .left)
        var limit = right - tw - 10
        var link = ""
        if let n = entry.replyTo { link = "reply to #\(n)" } else if let n = entry.answeredBy { link = "answered by #\(n)" }
        if !link.isEmpty {
            let f = UIFont.systemFont(ofSize: 12)
            let lw = width(link, f)
            draw(link, font: f, color: DSCStyle.ok, in: CGRect(x: limit - lw, y: ly, width: lw, height: 16), align: .left)
            limit -= lw + 10
        }
        let tech = "\(DSCStyle.khz(c.channelHz)) kHz – ECC \(DSCStyle.ecc(c)) – quality \(c.quality)%"
        draw(tech, font: .systemFont(ofSize: 12), color: DSCStyle.sub, in: CGRect(x: x, y: ly, width: limit - x, height: 16), align: .left)

        // Line 2: what it says
        let top = r.minY + 28
        draw(c.summary, font: .systemFont(ofSize: 15), color: DSCStyle.text,
             in: CGRect(x: x, y: top + (ly - top - 19) / 2, width: right - x, height: 19), align: .left)
    }

    private func drawStation(_ k: DSCCall.Kind, id: String, where w: String, x: CGFloat, y: CGFloat, width: CGFloat) {
        var cx = x
        let font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        if !DSCStyle.hasStation(k) {
            let tw = min(self.width(id, font), width)
            draw(id, font: font, color: DSCStyle.text, in: CGRect(x: cx, y: y, width: tw, height: 19), align: .left)
            cx += tw + 6
        } else {
            if let img = DSCStyle.icon(k, scale: 5, color: DSCStyle.text) {
                img.draw(in: CGRect(x: cx, y: y + 3, width: img.size.width, height: img.size.height))
                cx += img.size.width + 5
            }
            let flag = DSCStations.flag(of: id)
            if !flag.isEmpty {
                draw(flag, font: .systemFont(ofSize: 14), color: DSCStyle.text, in: CGRect(x: cx, y: y, width: 22, height: 19), align: .left)
                cx += 23
            }
            let name = DSCStyle.name(id) ?? id
            let tw = min(self.width(name, font), x + width - cx)
            draw(name, font: font, color: DSCStyle.text, in: CGRect(x: cx, y: y, width: tw, height: 19), align: .left)
            cx += tw + 6
        }
        let wh = DSCStyle.whereText(w)
        if !wh.isEmpty, x + width - cx > 30 {
            draw(wh, font: .systemFont(ofSize: 12), color: DSCStyle.sub,
                 in: CGRect(x: cx, y: y + 3, width: x + width - cx, height: 16), align: .left)
        }
    }

    private func drawArrow(x: CGFloat, y: CGFloat, length: CGFloat) {
        DSCStyle.text.set()
        let p = UIBezierPath()
        p.move(to: CGPoint(x: x, y: y))
        p.addLine(to: CGPoint(x: x + length - 6, y: y))
        p.lineWidth = 2
        p.stroke()
        let t = UIBezierPath()
        t.move(to: CGPoint(x: x + length - 7, y: y - 5))
        t.addLine(to: CGPoint(x: x + length, y: y))
        t.addLine(to: CGPoint(x: x + length - 7, y: y + 5))
        t.close()
        t.fill()
    }

    private func width(_ s: String, _ f: UIFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: f]).width)
    }

    private func draw(_ s: String, font: UIFont, color: UIColor, in rect: CGRect, align: NSTextAlignment) {
        guard rect.width > 4 else { return }
        let ps = NSMutableParagraphStyle()
        ps.alignment = align
        ps.lineBreakMode = .byTruncatingTail
        (s as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                             attributes: [.font: font, .foregroundColor: color, .paragraphStyle: ps], context: nil)
    }
}

/// The calls, newest on top, one panel each (tap to select), filtered as
/// the radio's filter button.
///
/// No panel is ever cut: `cardsShown` whole panels share the height
/// exactly, and scrolling stops on whole panels.
@MainActor
final class DSCCallListView: UIView, UITableViewDataSource, UITableViewDelegate {
    var onSelect: ((DSCEntry?) -> Void)?
    /// A call tapped by the user (not selected by the app): the iPhone
    /// (Pocket) then shows it.
    var onTap: ((DSCEntry) -> Void)?
    /// Panels in view at once.
    var cardsShown = 3 { didSet { setNeedsLayout() } }
    private var cardHeight: CGFloat = 88

    var filter: DSCCallFilter = .all { didSet { if filter != oldValue { reload() } } }
    /// Shown while there are no calls.
    var emptyText = "" { didSet { updateEmpty() } }
    private(set) var selectedID: Int?

    private var all: [DSCEntry] = []        // newest first
    private var shown: [DSCEntry] = []
    private let table = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()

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
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = cardHeight
        table.decelerationRate = .fast
        table.dataSource = self
        table.delegate = self
        table.indicatorStyle = .white
        table.register(Cell.self, forCellReuseIdentifier: "c")
        addSubview(table)
        emptyLabel.textColor = DSCStyle.sub
        emptyLabel.textAlignment = .center
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.numberOfLines = 2
        addSubview(emptyLabel)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        table.frame = bounds.insetBy(dx: 6, dy: 6)
        emptyLabel.frame = bounds.insetBy(dx: 16, dy: 0)
        // Whole panels sharing the height exactly.
        let h = (table.bounds.height / CGFloat(max(cardsShown, 1))).rounded(.down)
        if h > 20, h != cardHeight {
            cardHeight = h
            table.rowHeight = h
            table.reloadData()
        }
    }

    /// Scrolling stops on a whole panel.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        let step = cardHeight
        guard step > 0 else { return }
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        let y = (targetContentOffset.pointee.y / step).rounded() * step
        targetContentOffset.pointee.y = min(max(0, y), maxY)
    }

    func set(_ entries: [DSCEntry]) {
        all = entries
        reload()
    }

    func add(_ e: DSCEntry) {
        let previousNewest = shown.first?.call.id
        all.insert(e, at: 0)
        reload()
        // The newest shown is selected unless another one was chosen.
        if filter.passes(e.call), selectedID == nil || selectedID == previousNewest { select(e.call.id) }
    }

    func update(_ e: DSCEntry) {
        if let i = all.firstIndex(where: { $0.call.id == e.call.id }) { all[i] = e }
        reload()
        if selectedID == e.call.id { onSelect?(e) }
    }

    func clear() {
        all = []
        selectedID = nil
        reload()
        onSelect?(nil)
    }

    func select(_ id: Int?) {
        selectedID = id
        table.reloadData()
        onSelect?(shown.first { $0.call.id == id })
    }

    private func reload() {
        shown = all.filter { filter.passes($0.call) }
        table.reloadData()
        updateEmpty()
        // The selection hidden by the filter: the newest shown instead.
        if let id = selectedID, !shown.contains(where: { $0.call.id == id }) {
            select(shown.first?.call.id)
        }
    }

    private func updateEmpty() {
        emptyLabel.isHidden = !shown.isEmpty
        emptyLabel.text = all.isEmpty ? emptyText : emptyText.replacingOccurrences(of: "no calls yet", with: "no calls pass the filter")
    }

    // MARK: Table

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "c", for: indexPath) as! Cell
        let e = shown[indexPath.row]
        cell.card.entry = e
        cell.card.isSelected = e.call.id == selectedID
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        let e = shown[indexPath.row]
        select(e.call.id)
        onTap?(e)
    }

    private final class Cell: UITableViewCell {
        let card = DSCCallCardView()

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            backgroundColor = .clear
            selectionStyle = .none
            contentView.addSubview(card)
        }

        required init?(coder: NSCoder) { fatalError("Built in code") }

        override func layoutSubviews() {
            super.layoutSubviews()
            card.frame = contentView.bounds.inset(by: UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0))
        }
    }
}

/// The selected call in full, as the radio's detail card: the two
/// stations (with links to VesselFinder, opened in Safari inside the app),
/// what the call means, every field.
@MainActor
final class DSCDetailView: UIView, UITextViewDelegate {
    static let iconColumn: CGFloat = 46
    static let flagColumn: CGFloat = 74
    static let nameColumn: CGFloat = 100

    /// Presents the VesselFinder page.
    weak var presenter: UIViewController?
    private let textView = UITextView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        backgroundColor = DSCStyle.panel
        textView.backgroundColor = DSCStyle.panel
        textView.isEditable = false
        textView.isSelectable = true
        textView.delegate = self
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        textView.linkTextAttributes = [.foregroundColor: DSCStyle.select, .underlineStyle: NSUnderlineStyle.single.rawValue]
        textView.indicatorStyle = .white
        addSubview(textView)
        show(nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        textView.frame = bounds.insetBy(dx: 3, dy: 3)
    }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem,
                  defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = textItem.content else { return defaultAction }
        return UIAction { [weak self] _ in self?.open(url) }
    }

    private func open(_ url: URL) {
        guard let presenter else { return }
        let safari = SFSafariViewController(url: url)
        safari.preferredControlTintColor = DSCStyle.select
        presenter.present(safari, animated: true)
    }

    func show(_ e: DSCEntry?) {
        guard let e else {
            textView.attributedText = NSAttributedString(
                string: "Tap a call to see it in full.",
                attributes: [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: DSCStyle.sub])
            return
        }
        let c = e.call
        let cc = DSCStyle.color(c.category)
        let out = NSMutableAttributedString()
        func add(_ s: String, _ font: UIFont = .systemFont(ofSize: 15), _ color: UIColor = DSCStyle.text, link: URL? = nil) {
            var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if let link { a[.link] = link }
            out.append(NSAttributedString(string: s, attributes: a))
        }

        // Header
        add(" \(c.categoryName) ", .boldSystemFont(ofSize: 15), DSCStyle.darkText(c.category) ? .black : .white)
        out.addAttribute(.backgroundColor, value: cc, range: NSRange(location: 0, length: out.length))
        add("  #\(c.id)  \(c.formatName)   \(DSCStyle.time(c.time)) UTC\n\n", .systemFont(ofSize: 15, weight: .medium))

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
            add(label, .systemFont(ofSize: 12, weight: .semibold), DSCStyle.sub)
            add("\t")
            if let img = DSCStyle.icon(kind, scale: 6, color: DSCStyle.text) {
                let a = NSTextAttachment()
                a.image = img
                a.bounds = CGRect(x: 0, y: -1, width: img.size.width, height: img.size.height)
                out.append(NSAttributedString(attachment: a))
            }
            add("\t")
            let station = DSCStations.lookup(id)
            if DSCStyle.hasStation(kind) { add(DSCStations.flag(of: id), .systemFont(ofSize: 17)) }
            add("\t")
            add(station?.name ?? id, .systemFont(ofSize: 17, weight: .semibold))
            var sub = [String]()
            if station != nil { sub.append(id) }
            if !wh.isEmpty { sub.append(wh) }
            if let s = station {
                let more = [s.type, s.callSign].filter { !$0.isEmpty }.joined(separator: ", ")
                if !more.isEmpty { sub.append(more) }
            }
            add("\n\t\t\t" + sub.joined(separator: " – "), .systemFont(ofSize: 13), DSCStyle.sub)
            if DSCStyle.hasStation(kind), id.count == 9, !id.contains("?"), id.first != "0",
               let url = URL(string: "https://vesselfinder.com/vessels/details/\(id)") {
                add("   ")
                add("VesselFinder", .systemFont(ofSize: 13), DSCStyle.select, link: url)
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
        add("\n" + up + "\n\n", .systemFont(ofSize: 16, weight: .medium))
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
            add("\(k)  ", .systemFont(ofSize: 14), DSCStyle.sub)
            add("\(v)\n", .systemFont(ofSize: 14, weight: .medium), hl == .ok ? DSCStyle.ok : hl == .bad ? DSCStyle.bad : DSCStyle.text)
        }
        textView.attributedText = out
        textView.setContentOffset(.zero, animated: false)
    }
}
