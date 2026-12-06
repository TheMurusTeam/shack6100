import AppKit
import ShackCore
import X6100Kit

/// A DX spot as the waterfall shows it.
struct SpotLabel: Equatable {
    var hz: Int
    var text: String
    var tooltip: String
    var color: NSColor
}

/// The DX spots over the top of the waterfall: a tag with the callsign at
/// its frequency, a little below the band plan (so the waterfall shows
/// between them), in up to four rows so that close ones do not overlap (the
/// ones that find no room are left out); a tick from each tag up to the
/// top edge, the bottom of the band plan. A click on a tag tunes to it;
/// elsewhere clicks go through to the waterfall.
final class SpotLabelsView: NSView {
    var onTune: ((Int) -> Void)?
    var labels: [SpotLabel] = [] { didSet { if labels != oldValue { relayout() } } }
    var geometry: ScopeGeometry? { didSet { if geometry != oldValue { relayout() } } }

    static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
    private static let rowHeight: CGFloat = 15
    private static let maxRows = 4
    /// Free waterfall between the band plan and the first row of tags (the
    /// ticks run across it).
    @IBInspectable var topMargin: CGFloat = 40 { didSet { relayout() } }

    private struct Placed {
        var rect: NSRect
        var tickX: CGFloat
        var label: SpotLabel
    }

    private var placed: [Placed] = []

    override var isFlipped: Bool { false }
    override var isOpaque: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    private func relayout() {
        placed = []
        removeAllToolTips()
        guard let g = geometry, bounds.width > 0 else { needsDisplay = true; return }
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font]
        var rowEnds = [CGFloat](repeating: -.infinity, count: Self.maxRows)
        let visible = labels.compactMap { l -> (CGFloat, SpotLabel)? in
            g.x(for: l.hz, width: bounds.width).map { ($0, l) }
        }.sorted { $0.0 < $1.0 }
        for (x, l) in visible {
            let w = (l.text as NSString).size(withAttributes: attributes).width + 8
            var left = (x - w / 2).rounded()
            left = min(max(left, 0), bounds.width - w)
            guard let row = rowEnds.firstIndex(where: { left >= $0 + 2 }) else { continue }
            rowEnds[row] = left + w
            let y = bounds.maxY - topMargin - CGFloat(row + 1) * Self.rowHeight - CGFloat(row) * 2
            let rect = NSRect(x: left, y: y, width: w, height: Self.rowHeight)
            placed.append(Placed(rect: rect, tickX: x.rounded() + 0.5, label: l))
            addToolTip(rect, owner: self, userData: nil)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // The ticks first: a lower tag's tick passes behind the tags above.
        for p in placed {
            // From the tag up to the top edge, at the frequency.
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: p.tickX, y: p.rect.maxY))
            tick.line(to: NSPoint(x: p.tickX, y: bounds.maxY))
            p.label.color.setStroke()
            tick.lineWidth = 1
            tick.stroke()
        }
        for p in placed {
            let path = NSBezierPath(roundedRect: p.rect, xRadius: 3, yRadius: 3)
            p.label.color.withAlphaComponent(p.label.color.alphaComponent * 0.85).setFill()
            path.fill()
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.black]
            let s = p.label.text as NSString
            let size = s.size(withAttributes: attributes)
            s.draw(at: NSPoint(x: p.rect.midX - size.width / 2, y: p.rect.midY - size.height / 2), withAttributes: attributes)
        }
    }

    /// Only the tags take clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        return placed.contains { $0.rect.contains(p) } ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let hit = placed.last(where: { $0.rect.contains(p) }) { onTune?(hit.label.hz) }
    }

    /// Right-click on a tag: the spotted call on QRZ.COM.
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard let hit = placed.last(where: { $0.rect.contains(p) }) else { return nil }
        let m = NSMenu()
        QRZ.addItem(to: m, from: hit.label.text)
        if m.items.last?.isSeparatorItem == true { m.removeItem(at: m.items.count - 1) }
        return m.items.isEmpty ? nil : m
    }

    override func resetCursorRects() {
        for p in placed { addCursorRect(p.rect, cursor: .pointingHand) }
    }
}

extension SpotLabelsView: NSViewToolTipOwner {
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        placed.first { $0.rect.contains(point) }?.label.tooltip ?? ""
    }
}

extension SpotLabel {
    /// One formatter for all tags (making one per tag was slow).
    @MainActor private static let utc: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm"
        return f
    }()

    /// Colours: a person's spot amber, RBN CW/RTTY cyan, RBN digital
    /// violet; older ones fainter.
    @MainActor
    init(_ spot: DXSpot, maxAge: TimeInterval, now: Date = Date()) {
        let base: NSColor
        if spot.source == .cluster {
            base = NSColor(srgbRed: 1.0, green: 0.78, blue: 0.25, alpha: 1)
        } else if let m = spot.mode, ["CW", "RTTY"].contains(m) {
            base = NSColor(srgbRed: 0.35, green: 0.85, blue: 1.0, alpha: 1)
        } else {
            base = NSColor(srgbRed: 0.8, green: 0.6, blue: 1.0, alpha: 1)
        }
        let age = min(max(now.timeIntervalSince(spot.time) / max(maxAge, 1), 0), 1)
        let khz = String(format: "%.1f", Double(spot.frequency) / 1000)
        var tip = "\(spot.call)  \(khz) kHz\nde \(spot.spotter) at \(Self.utc.string(from: spot.time)) UTC"
        if !spot.comment.isEmpty { tip += "\n\(spot.comment)" }
        self.init(hz: spot.frequency, text: spot.call, tooltip: tip,
                  color: base.withAlphaComponent(CGFloat(1 - 0.55 * age)))
    }
}
