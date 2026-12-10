import UIKit
import ShackCore
import X6100Kit

/// The FT8/FT4/FT2 messages, as the Mac's FTxMessageList: columns UTC, dB,
/// DT, Freq, Message, Country, km, a separator row for each slot, rows
/// filled as on the radio (CQ green, to you red, yours blue, the DX
/// station's amber). The data is ShackCore's FTxMessageLog.
///
/// - Double-tap a message: answer its sender (`onAnswer`).
/// - Touch and hold: Answer, and the calls on QRZ.COM.
/// - It follows the newest rows while scrolled to the bottom.
@MainActor
final class FTxMessageListView: UIView, UITableViewDataSource, UITableViewDelegate {
    let log = FTxMessageLog()
    /// Answer this message's sender.
    var onAnswer: ((FTxMessage, FTxDecode, Double) -> Void)?
    /// The rows shown changed (the iPhone, Pocket, then tells the Watch).
    var onReload: (() -> Void)?

    static let font = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    static let textColor = UIColor.white
    static let separatorTextColor = UIColor(white: 0.75, alpha: 1)
    static let background = UIColor.black
    static let cqFill = UIColor(red: 0, green: 0xDD / 510.0, blue: 0, alpha: 1)
    static let toMeFill = UIColor(red: 0.5, green: 0, blue: 0, alpha: 1)
    static let txFill = UIColor(red: 0, green: 0, blue: 0.5, alpha: 1)
    static let dxFill = UIColor(red: 0.55, green: 0.36, blue: 0, alpha: 1)
    static let separatorFill = UIColor(white: 0x30 / 510.0, alpha: 1)

    /// Width 0: the message column, which takes what is left.
    static let columns: [(title: String, width: CGFloat, alignment: NSTextAlignment)] = [
        ("UTC", 72, .left), ("dB", 36, .right), ("DT", 38, .right), ("Freq", 46, .right),
        ("Message", 0, .left), ("Country", 150, .left), ("km", 52, .right),
    ]
    static let spacing: CGFloat = 8

    /// The columns shown: all on the iPad; on the iPhone (Pocket) only dB,
    /// Message and Country, the country narrower.
    static let shownColumns: [Int] = isPhone ? [1, 4, 5] : Array(columns.indices)
    private static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private static func width(of i: Int) -> CGFloat {
        isPhone && i == 5 ? 104 : columns[i].width
    }
    static let rowHeight: CGFloat = 22

    private let header = HeaderView()
    private let table = UITableView(frame: .zero, style: .plain)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        backgroundColor = Self.background
        clipsToBounds = true
        addSubview(header)
        table.backgroundColor = Self.background
        table.separatorStyle = .none
        table.rowHeight = Self.rowHeight
        table.estimatedRowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.indicatorStyle = .white
        table.allowsSelection = true
        table.register(Cell.self, forCellReuseIdentifier: "m")
        table.register(SeparatorCell.self, forCellReuseIdentifier: "s")
        addSubview(table)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        table.addGestureRecognizer(doubleTap)

        log.onChange = { [weak self] in self?.reload() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 22)
        table.frame = CGRect(x: 0, y: 22, width: bounds.width, height: max(bounds.height - 22, 0))
    }

    /// Frames of the columns across `width`, one per column; the columns
    /// not shown (`shownColumns`) get an empty frame.
    static func columnFrames(width: CGFloat, height: CGFloat) -> [CGRect] {
        let fixed = shownColumns.reduce(0) { $0 + Self.width(of: $1) } + spacing * CGFloat(shownColumns.count + 1)
        let flexible = max(width - fixed, 80)
        var x = spacing
        return columns.indices.map { i in
            guard shownColumns.contains(i) else { return .zero }
            let w = Self.width(of: i) == 0 ? flexible : Self.width(of: i)
            defer { x += w + spacing }
            return CGRect(x: x, y: 0, width: w, height: height)
        }
    }

    // MARK: Content

    private func reload() {
        // Follow the newest rows only while at the bottom.
        let atBottom = table.contentOffset.y + table.bounds.height >= table.contentSize.height - Self.rowHeight * 2
        table.reloadData()
        if atBottom || table.contentSize.height <= table.bounds.height { scrollToEnd() }
        onReload?()
    }

    func scrollToEnd() {
        let n = log.rows.count
        guard n > 0 else { return }
        table.layoutIfNeeded()
        table.scrollToRow(at: IndexPath(row: n - 1, section: 0), at: .bottom, animated: false)
    }

    private func fill(for row: FTxMessageLog.Row) -> UIColor? {
        switch log.kind(of: row) {
        case .separator: return Self.separatorFill
        case .tx: return Self.txFill
        case .toMe: return Self.toMeFill
        case .dx: return Self.dxFill
        case .cq: return Self.cqFill
        case .plain: return nil
        }
    }

    // MARK: UITableViewDataSource

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { log.rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = log.rows[indexPath.row]
        switch row {
        case .slot(_, let title):
            let cell = tableView.dequeueReusableCell(withIdentifier: "s", for: indexPath) as! SeparatorCell
            cell.label.text = "— \(title) —"
            return cell
        case .message(let time, let d, let m, let info, let isTX):
            let cell = tableView.dequeueReusableCell(withIdentifier: "m", for: indexPath) as! Cell
            let km = isTX ? nil : (info.km ?? log.distance(of: m))
            cell.set([
                FTxMessageLog.utcText(time),
                isTX ? "TX" : String(format: "%+d", d.snr),
                isTX ? "" : String(format: "%.1f", d.dt),
                "\(d.frequency)",
                m.text,
                info.flag.isEmpty ? info.country : "\(info.flag) \(info.country)",
                km.map { "\($0)" } ?? "",
            ], fill: fill(for: row))
            return cell
        }
    }

    // MARK: UITableViewDelegate

    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        guard case .message = log.rows[indexPath.row] else { return nil }
        return indexPath
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        guard let ip = table.indexPathForRow(at: g.location(in: table)) else { return }
        answer(row: ip.row)
    }

    private func answer(row: Int) {
        guard log.rows.indices.contains(row),
              case .message(let time, let d, let m, _, let isTX) = log.rows[row], !isTX else { return }
        onAnswer?(m, d, time)
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        let row = indexPath.row
        guard case .message(_, _, let m, _, let isTX) = log.rows[row], !isTX else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var items: [UIMenuElement] = []
            if let from = m.from, from != "<...>" {
                items.append(UIAction(title: "Answer \(from)", image: UIImage(systemName: "arrowshape.turn.up.left")) { [weak self] _ in
                    self?.answer(row: row)
                })
            }
            var seen = Set<String>()
            let own = Callsign.base(self.log.ownCall)
            for c in [m.from, m.to].compactMap({ $0 }) {
                guard let call = Callsign.base(c), call != own, seen.insert(call).inserted,
                      let url = URL(string: "https://www.qrz.com/db/\(call)") else { continue }
                items.append(UIAction(title: "\(call) on QRZ.COM", image: UIImage(systemName: "safari")) { _ in
                    UIApplication.shared.open(url)
                })
            }
            return items.isEmpty ? nil : UIMenu(children: items)
        }
    }

    // MARK: Views

    private final class HeaderView: UIView {
        private let labels: [UILabel] = FTxMessageListView.columns.map { c in
            let l = UILabel()
            l.text = c.title
            l.textAlignment = c.alignment
            l.font = .systemFont(ofSize: 12, weight: .semibold)
            l.textColor = UIColor(white: 0.7, alpha: 1)
            return l
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = UIColor(white: 0.1, alpha: 1)
            labels.forEach(addSubview)
        }

        required init?(coder: NSCoder) { fatalError("Built in code") }

        override func layoutSubviews() {
            super.layoutSubviews()
            for (l, f) in zip(labels, FTxMessageListView.columnFrames(width: bounds.width, height: bounds.height)) { l.frame = f }
        }
    }

    private final class Cell: UITableViewCell {
        private let labels: [UILabel] = FTxMessageListView.columns.enumerated().map { i, c in
            let l = UILabel()
            l.textAlignment = c.alignment
            l.font = i == 5 ? .systemFont(ofSize: 13) : FTxMessageListView.font
            l.textColor = FTxMessageListView.textColor
            l.lineBreakMode = .byTruncatingTail
            return l
        }

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            labels.forEach(contentView.addSubview)
            selectedBackgroundView = UIView()
        }

        required init?(coder: NSCoder) { fatalError("Built in code") }

        func set(_ texts: [String], fill: UIColor?) {
            for (l, t) in zip(labels, texts) { l.text = t }
            let base = fill ?? FTxMessageListView.background
            backgroundColor = base
            contentView.backgroundColor = .clear
            // Selected: lighter.
            let lighter: UIColor
            if fill == nil {
                lighter = UIColor(white: 0.25, alpha: 1)
            } else {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                base.getRed(&r, green: &g, blue: &b, alpha: &a)
                lighter = UIColor(red: r + (1 - r) * 0.25, green: g + (1 - g) * 0.25, blue: b + (1 - b) * 0.25, alpha: 1)
            }
            selectedBackgroundView?.backgroundColor = lighter
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let frames = FTxMessageListView.columnFrames(width: contentView.bounds.width, height: contentView.bounds.height)
            for (l, f) in zip(labels, frames) { l.frame = f }
        }
    }

    private final class SeparatorCell: UITableViewCell {
        let label = UILabel()

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            backgroundColor = FTxMessageListView.separatorFill
            selectionStyle = .none
            label.font = .systemFont(ofSize: 11)
            label.textColor = FTxMessageListView.separatorTextColor
            label.textAlignment = .center
            contentView.addSubview(label)
        }

        required init?(coder: NSCoder) { fatalError("Built in code") }

        override func layoutSubviews() {
            super.layoutSubviews()
            label.frame = contentView.bounds
        }
    }
}
