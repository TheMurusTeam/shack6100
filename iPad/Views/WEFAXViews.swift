import UIKit
import ShackCore
import X6100Kit

/// The fax being received, scaled to the view's width. Normal zoom: like
/// paper coming out of a fax machine, the newest row at the bottom,
/// following it unless scrolled up to look at older rows. Full: the whole
/// fax in the view. Double tap: switches zoom (`onDoubleTap`).
///
/// The picture is a layer's contents: scaled by the GPU, not redrawn.
@MainActor
final class FaxView: UIView {
    enum Zoom { case normal, full }

    private let scrollView = UIScrollView()
    private let page = UIView()
    private var picture: CGImage?
    private var rows = 0

    var zoom = Zoom.normal { didSet { if zoom != oldValue { layOut(follow: true) } } }
    var onDoubleTap: (() -> Void)?

    /// The iPhone (Pocket): pinch to enlarge the fax (Normal only), never
    /// below the view's width; double tap: back to the width, or 2.5× there.
    /// The iPad leaves it off (its Zoom menu and double tap stay).
    var pinchZooms = false {
        didSet {
            pinch.isEnabled = pinchZooms
            if !pinchZooms { magnification = 1 }
        }
    }
    /// How much wider than the view the picture is (Normal, pinch).
    private var magnification: CGFloat = 1
    private static let maxMagnification: CGFloat = 6
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
    private var pinchStart: CGFloat = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        build()
    }

    private func build() {
        backgroundColor = .black
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.backgroundColor = .black
        scrollView.indicatorStyle = .white
        scrollView.alwaysBounceVertical = false
        scrollView.contentInsetAdjustmentBehavior = .never
        addSubview(scrollView)
        page.layer.contentsGravity = .resize
        page.layer.magnificationFilter = .linear
        page.layer.minificationFilter = .trilinear
        page.backgroundColor = .black
        scrollView.addSubview(page)
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
        pinch.isEnabled = false
        addGestureRecognizer(pinch)
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        guard pinchZooms else {
            onDoubleTap?()
            return
        }
        magnify(to: magnification > 1 ? 1 : 2.5, around: g.location(in: self))
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            pinchStart = magnification
        case .changed:
            magnify(to: pinchStart * g.scale, around: g.location(in: self))
        default:
            break
        }
    }

    /// The picture `m` times the view's width (1…6), the point under
    /// `point` (in this view) kept there.
    private func magnify(to m: CGFloat, around point: CGPoint) {
        guard zoom == .normal, rows > 0 else { return }
        let m = min(max(m, 1), Self.maxMagnification)
        guard m != magnification else { return }
        // Where the point is in the picture, as fractions.
        let inContent = CGPoint(x: point.x + scrollView.contentOffset.x, y: point.y + scrollView.contentOffset.y)
        let old = page.frame
        let fx = old.width > 0 ? (inContent.x - old.minX) / old.width : 0
        let fy = old.height > 0 ? (inContent.y - old.minY) / old.height : 0
        magnification = m
        layOut(follow: false)
        let new = page.frame
        let target = CGPoint(x: new.minX + fx * new.width - point.x, y: new.minY + fy * new.height - point.y)
        let maxX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        scrollView.contentOffset = CGPoint(x: min(max(target.x, 0), maxX), y: min(max(target.y, 0), maxY))
    }

    /// Shows `image` (the fax, or the cleaned one), `rows` tall.
    func show(_ image: CGImage?, rows: Int) {
        let follow = isAtBottom
        picture = image
        self.rows = image == nil ? 0 : rows
        page.layer.contents = image
        layOut(follow: follow)
    }

    private var lastSize = CGSize.zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        layOut(follow: true)
    }

    private var isAtBottom: Bool {
        scrollView.contentOffset.y + scrollView.bounds.height >= scrollView.contentSize.height - 4
    }

    /// Normal: the content as tall as the picture (at the view's width), at
    /// least as tall as the view; the picture at its bottom. Full: the
    /// picture fits in the view, centred.
    private func layOut(follow: Bool) {
        let view = scrollView.bounds.size
        guard view.width > 0, view.height > 0 else { return }
        let n = CGFloat(rows)
        let w = CGFloat(WEFAX.width)
        page.isHidden = rows == 0
        switch zoom {
        case .full:
            let scale = n > 0 ? min(view.width / w, view.height / n) : 0
            let size = CGSize(width: (w * scale).rounded(), height: (n * scale).rounded())
            page.frame = CGRect(x: ((view.width - size.width) / 2).rounded(),
                                y: ((view.height - size.height) / 2).rounded(),
                                width: size.width, height: size.height)
            scrollView.contentSize = view
            scrollView.contentOffset = .zero
        case .normal:
            // Wider than the view when pinched (the iPhone).
            let width = (view.width * magnification).rounded()
            let pictureHeight = (n * width / w).rounded()
            let height = max(pictureHeight, view.height)
            page.frame = CGRect(x: 0, y: height - pictureHeight, width: width, height: pictureHeight)
            scrollView.contentSize = CGSize(width: width, height: height)
            if follow {
                // Down to the newest lines; sideways where the user left it.
                let x = min(scrollView.contentOffset.x, max(0, width - view.width))
                scrollView.contentOffset = CGPoint(x: max(0, x), y: max(0, height - view.height))
            }
        }
    }
}

/// The schedule of the station the radio is tuned to: the next broadcast
/// on top, then the list (UTC, local time, how long until it, the chart),
/// the next one in the accent colour. Refreshed every 30 s while shown.
@MainActor
final class WEFAXScheduleView: UIView, UITableViewDataSource {
    var station: WEFAXFrequency? {
        didSet {
            guard station != oldValue else { return }
            reload(scrollToNext: true)
        }
    }

    private let titleLabel = UILabel()
    private let nextLabel = UILabel()
    private let noteLabel = UILabel()
    private let table = UITableView(frame: .zero, style: .plain)
    private var timer: Timer?
    private var now = 0
    private var nextIndex: Int?

    private static let accent = UIColor.systemOrange
    private static let cell = "row"

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        build()
    }

    private func build() {
        backgroundColor = DSCStyle.panel
        layer.cornerRadius = 8
        layer.borderWidth = 1
        layer.borderColor = DSCStyle.line.cgColor
        clipsToBounds = true
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = DSCStyle.text
        nextLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        nextLabel.textColor = Self.accent
        nextLabel.numberOfLines = 2
        noteLabel.font = .systemFont(ofSize: 12)
        noteLabel.textColor = DSCStyle.sub
        noteLabel.numberOfLines = 2
        let stack = UIStackView(arrangedSubviews: [titleLabel, nextLabel, noteLabel])
        stack.axis = .vertical
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        table.translatesAutoresizingMaskIntoConstraints = false
        table.dataSource = self
        table.allowsSelection = false
        table.backgroundColor = .clear
        table.separatorColor = DSCStyle.line
        table.indicatorStyle = .white
        table.rowHeight = 26
        table.register(Row.self, forCellReuseIdentifier: Self.cell)
        addSubview(table)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            table.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 8),
            table.leadingAnchor.constraint(equalTo: leadingAnchor),
            table.trailingAnchor.constraint(equalTo: trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        reload(scrollToNext: true)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload(scrollToNext: false) }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        reload(scrollToNext: true)
    }

    func reload(scrollToNext: Bool) {
        now = WEFAXBroadcast.utcMinute(Date())
        if let s = station {
            let name = s.call.isEmpty ? s.place : s.call
            titleLabel.text = "\(name)  \(WEFAXSession.khz(s.hz)) kHz  \(s.place), \(s.country)"
            nextIndex = WEFAXBroadcast.next(in: s.schedule, now: now)
            if let i = nextIndex {
                let b = s.schedule[i]
                nextLabel.text = "Next: \(b.time) UTC (\(WEFAXTimes.local(b.minute)) local), "
                    + "\(WEFAXBroadcast.waitText(b.wait(now: now)))\n\(b.text)"
            } else {
                nextLabel.text = "No schedule for this frequency."
            }
            noteLabel.text = s.note
            noteLabel.isHidden = s.note.isEmpty
        } else {
            nextIndex = nil
            titleLabel.text = "Not a station of the list"
            nextLabel.text = String(format: "%02ld:%02ld UTC", now / 60, now % 60)
            noteLabel.text = nil
            noteLabel.isHidden = true
        }
        table.reloadData()
        if scrollToNext, let next = nextIndex, table.numberOfRows(inSection: 0) > next {
            // The next one with a few earlier ones above it.
            table.scrollToRow(at: IndexPath(row: max(0, next - 3), section: 0), at: .top, animated: false)
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        station?.schedule.count ?? 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cell, for: indexPath) as! Row
        if let b = station?.schedule[indexPath.row] {
            cell.set(b, now: now, isNext: indexPath.row == nextIndex)
        }
        return cell
    }

    /// UTC, local time, how long until it, the chart.
    private final class Row: UITableViewCell {
        private let utc = UILabel()
        private let local = UILabel()
        private let when = UILabel()
        private let chart = UILabel()

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            backgroundColor = .clear
            let stack = UIStackView(arrangedSubviews: [utc, local, when, chart])
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(stack)
            for (l, w) in [(utc, 46.0), (local, 46.0), (when, 74.0)] {
                l.widthAnchor.constraint(equalToConstant: w).isActive = true
            }
            chart.lineBreakMode = .byTruncatingTail
            chart.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
                stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
                stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            ])
        }

        required init?(coder: NSCoder) {
            fatalError("Made in code")
        }

        func set(_ b: WEFAXBroadcast, now: Int, isNext: Bool) {
            utc.text = b.time
            local.text = WEFAXTimes.local(b.minute)
            when.text = WEFAXBroadcast.waitText(b.wait(now: now))
            chart.text = b.text
            let weight: UIFont.Weight = isNext ? .bold : .regular
            let color = isNext ? WEFAXScheduleView.accent : DSCStyle.text
            for l in [utc, local, when] {
                l.font = .monospacedDigitSystemFont(ofSize: 13, weight: weight)
                l.textColor = color
            }
            chart.font = .systemFont(ofSize: 13, weight: weight)
            chart.textColor = color
        }
    }
}
