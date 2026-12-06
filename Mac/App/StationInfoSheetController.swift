import AppKit
import ShackCore
import X6100Kit

/// PHONE, the (i) button: what EiBi says is on the air on a frequency, in a
/// sheet over the main window. One section per station (the nearest
/// first, ±2 kHz as the radio's Broadcast Info): name, frequency, hours,
/// days, country, language, target, remarks; three sections fit, more
/// scroll. A snapshot of the moment it opens. Return or Esc closes.
@MainActor
final class StationInfoSheetController: NSWindowController {
    private let hz: Int
    private let stations: [BroadcastSchedule.Station]
    private let channelName: String?

    /// Opens over `parent`; the sheet keeps itself alive until closed.
    private static var current: StationInfoSheetController?

    static func show(over parent: NSWindow, hz: Int) {
        guard current == nil else { return }
        let lib = ChannelLibrary.shared
        let c = StationInfoSheetController(hz: hz, stations: lib.stations(at: hz),
                                           channelName: lib.channel(at: hz)?.name)
        current = c
        parent.beginSheet(c.window!) { _ in current = nil }
    }

    private init(hz: Int, stations: [BroadcastSchedule.Station], channelName: String?) {
        self.hz = hz
        self.stations = stations
        self.channelName = channelName
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                         styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        w.minSize = NSSize(width: 460, height: 320)
        super.init(window: w)
        build()
    }

    required init?(coder: NSCoder) { fatalError("built in code") }

    // MARK: Layout

    private func build() {
        guard let content = window?.contentView else { return }

        let title = NSTextField(labelWithString: String(format: "%.1f kHz", Double(hz) / 1000))
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 20, y: 484, width: 300, height: 20)
        title.autoresizingMask = [.minYMargin]
        content.addSubview(title)

        let subtitle = NSTextField(labelWithString: summary())
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.frame = NSRect(x: 20, y: 464, width: 520, height: 16)
        subtitle.autoresizingMask = [.width, .minYMargin]
        content.addSubview(subtitle)

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 56, width: 520, height: 400))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        content.addSubview(scroll)

        let doc = StationInfoDocumentView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])

        if stations.isEmpty {
            let none = NSTextField(wrappingLabelWithString: ChannelLibrary.shared.schedule == nil
                ? "The EiBi schedule has not been read yet."
                : "EiBi has no station on the air within 2 kHz of this frequency now.")
            none.textColor = .secondaryLabelColor
            stack.addArrangedSubview(padded(none))
        }
        for (n, s) in stations.enumerated() {
            if n > 0 {
                let line = NSBox()
                line.boxType = .separator
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            let section = self.section(s)
            stack.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let close = NSButton(title: "Close", target: self, action: #selector(closeSheet(_:)))
        close.bezelStyle = .rounded
        close.frame = NSRect(x: 460, y: 14, width: 80, height: 30)
        close.autoresizingMask = [.minXMargin, .maxYMargin]
        close.keyEquivalent = "\r"
        content.addSubview(close)
        // Esc closes too.
        let esc = NSButton(title: "", target: self, action: #selector(closeSheet(_:)))
        esc.keyEquivalent = "\u{1b}"
        esc.frame = .zero
        esc.isBordered = false
        content.addSubview(esc)
    }

    private func summary() -> String {
        let n = stations.count
        var s = n == 0 ? "No station on the air" : (n == 1 ? "1 station on the air" : "\(n) stations on the air")
        s += " (EiBi, \(Self.utcNow()) UTC)"
        if let channelName { s += " · Channel: \(channelName)" }
        return s
    }

    /// One station: its name, then label/value rows.
    private func section(_ s: BroadcastSchedule.Station) -> NSView {
        let name = NSTextField(labelWithString: s.name)
        name.font = .systemFont(ofSize: 15, weight: .bold)
        name.textColor = .systemOrange
        name.lineBreakMode = .byTruncatingTail

        var rows: [(String, String)] = [
            ("Frequency", String(format: "%.1f kHz", s.khz)
                + (s.hz == hz ? "" : String(format: "  (%+.1f kHz)", Double(s.hz - hz) / 1000))),
            ("Time (UTC)", s.time),
            ("Days", Self.days(s.days)),
        ]
        if !s.itu.isEmpty { rows.append(("Country (ITU)", s.itu)) }
        if !s.language.isEmpty { rows.append(("Language", s.language)) }
        if !s.target.isEmpty { rows.append(("Target", s.target)) }
        if !s.remarks.isEmpty { rows.append(("Remarks", s.remarks)) }

        let grid = NSGridView(views: rows.map { label, value in
            let l = NSTextField(labelWithString: label)
            l.textColor = .secondaryLabelColor
            l.alignment = .right
            let v = NSTextField(wrappingLabelWithString: value)
            v.isSelectable = true
            v.preferredMaxLayoutWidth = 360
            return [l, v]
        })
        grid.rowSpacing = 4
        grid.columnSpacing = 10
        grid.column(at: 0).width = 100
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline

        let v = NSStackView(views: [name, grid])
        v.orientation = .vertical
        v.alignment = .leading
        v.spacing = 8
        return padded(v)
    }

    private func padded(_ v: NSView) -> NSView {
        let box = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            v.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -14),
            v.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            v.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
        ])
        return box
    }

    // MARK: Text

    /// EiBi days: "" every day; digits 1…7 = Monday…Sunday; anything else
    /// ("Sa", "Mo-Fr", "irr", …) as written.
    static func days(_ d: String) -> String {
        let t = d.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return "Every day" }
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        guard t.allSatisfy({ ("1"..."7").contains($0) }) else { return t }
        let set = Set(t.compactMap { Int(String($0)) })
        if set.count == 7 { return "Every day" }
        return set.sorted().map { names[$0 - 1] }.joined(separator: " ")
    }

    private static func utcNow() -> String {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm"
        return f.string(from: Date())
    }

    // MARK: Actions

    @objc private func closeSheet(_ sender: Any?) {
        guard let w = window else { return }
        w.sheetParent?.endSheet(w)
    }
}

/// Top-down document view, so the sections start at the top of the scroll.
private final class StationInfoDocumentView: NSView {
    override var isFlipped: Bool { true }
}
