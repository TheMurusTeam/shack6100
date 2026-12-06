import AppKit
import ShackCore
import X6100Kit

/// Waterfall of the FT8/FT4/FT2 app: audio Hz across (`low`…`high`),
/// newest row on top, from the Mac's own analysis of the receive audio
/// (X6100Kit AudioWaterfall). On it:
///
/// - the frequency axis along the top;
/// - a line at the start of every slot, with its UTC time;
/// - the TX marker (as wide as the signal): click or drag to move it;
/// - the RX marker (green), on the DX station: shown only.
///
/// Style adjustable in the XIB (Attributes inspector), if the view is
/// placed in one.
final class FTxWaterfallView: NSView {
    /// The user moved the TX marker (lowest tone, Hz).
    var onTXChange: ((Int) -> Void)?

    var low = FTx.shownLow { didSet { overlay.needsDisplay = true } }
    var high = FTx.shownHigh { didSet { overlay.needsDisplay = true } }
    var ftxProtocol: FTxProtocol = .ft8 { didSet { overlay.needsDisplay = true } }
    var txHz: Int = FTx.defaultTXHz { didSet { if txHz != oldValue { overlay.needsDisplay = true } } }
    var rxHz: Int? { didSet { if rxHz != oldValue { overlay.needsDisplay = true } } }

    /// Colours of the rows: 0 = Gauss (the radio's default), 1 = Legacy.
    @IBInspectable var palette: Int = 0
    @IBInspectable var axisHeight: CGFloat = 16 { didSet { needsLayout = true } }
    @IBInspectable var axisFontSize: CGFloat = 10 { didSet { overlay.needsDisplay = true } }
    @IBInspectable var axisTextColor: NSColor = NSColor(calibratedWhite: 0.75, alpha: 1) { didSet { overlay.needsDisplay = true } }
    @IBInspectable var axisBackgroundColor: NSColor = .black { didSet { overlay.needsDisplay = true } }
    @IBInspectable var txFillColor: NSColor = NSColor.systemRed.withAlphaComponent(0.30) { didSet { overlay.needsDisplay = true } }
    @IBInspectable var txBorderColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.6) { didSet { overlay.needsDisplay = true } }
    @IBInspectable var rxFillColor: NSColor = NSColor.systemGreen.withAlphaComponent(0.30) { didSet { overlay.needsDisplay = true } }
    @IBInspectable var rxBorderColor: NSColor = NSColor.systemGreen.withAlphaComponent(0.8) { didSet { overlay.needsDisplay = true } }
    @IBInspectable var slotLineColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.35) { didSet { overlay.needsDisplay = true } }
    @IBInspectable var slotTextColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.75) { didSet { overlay.needsDisplay = true } }

    /// Rows per point of height (2: one row per pixel on Retina). At 15
    /// rows a second, 150 pt show 20 s.
    static let rowsPerPoint: CGFloat = 2
    private let historyRows = 1200
    private var columns = 0
    private var pixels: [UInt32] = []
    /// Time (s since 1970) of each history row, newest first.
    private var rowTimes: [Double] = []
    /// The rows, as its layer's contents (the GPU scales them).
    private let rowsView = RowsView(frame: .zero)
    private let overlay = Overlay(frame: .zero)
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let black = WaterfallPalette.pack(r: 0, g: 0, b: 0)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        addSubview(rowsView)
        overlay.owner = self
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
    }

    override var acceptsFirstResponder: Bool { true }

    /// Where the rows go (below the axis), in the overlay's flipped
    /// coordinates (y down from the top). Only x is used for the mouse.
    var plotRect: NSRect {
        NSRect(x: 0, y: axisHeight, width: bounds.width, height: max(bounds.height - axisHeight, 1))
    }

    /// Columns the analysis should compute: one per point of width.
    var plotColumns: Int { max(Int(plotRect.width.rounded()), 2) }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // This view is not flipped: the rows sit at the bottom.
        let p = plotRect
        rowsView.frame = NSRect(x: p.minX, y: 0, width: p.width, height: p.height)
        CATransaction.commit()
        updateImage()
    }

    private var visibleRows: Int {
        min(historyRows, max(1, Int((plotRect.height * Self.rowsPerPoint).rounded())))
    }

    // MARK: Data

    func add(_ rows: [AudioWaterfall.Row]) {
        guard !rows.isEmpty else { return }
        for row in rows {
            let n = row.values.count
            guard n > 1 else { continue }
            if n != columns {
                // A new width (the window resized): the history so far,
                // stretched to it, times kept; from nothing, black.
                var resized = [UInt32](repeating: Self.black, count: n * historyRows)
                let old = columns
                if old > 0, pixels.count == old * historyRows {
                    for r in 0..<historyRows {
                        for c in 0..<n { resized[r * n + c] = pixels[r * old + c * old / n] }
                    }
                } else {
                    rowTimes = [Double](repeating: 0, count: historyRows)
                }
                columns = n
                pixels = resized
            }
            pixels.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                memmove(base + n, base, (historyRows - 1) * n * MemoryLayout<UInt32>.size)
                for i in 0..<n {
                    base[i] = WaterfallPalette.color(UInt8((row.values[i] * 200).rounded()), palette: palette)
                }
            }
            rowTimes.removeLast()
            rowTimes.insert(row.time, at: 0)
        }
        updateImage()
        overlay.needsDisplay = true
    }

    func clear() {
        columns = 0
        pixels = []
        rowTimes = []
        rowsView.layer?.contents = nil
        overlay.needsDisplay = true
    }

    private func updateImage() {
        let rows = visibleRows
        guard columns > 0, pixels.count >= rows * columns else { return }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: UnsafeBufferPointer(rebasing: $0[0..<(rows * columns)])) }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: columns, height: rows,
                                  bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4,
                                  space: Self.colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent)
        else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rowsView.layer?.contents = image
        CATransaction.commit()
    }

    // MARK: Geometry

    func x(forHz hz: Double) -> CGFloat {
        let p = plotRect
        return p.minX + CGFloat((hz - Double(low)) / Double(max(high - low, 1))) * p.width
    }

    func hz(forX x: CGFloat) -> Double {
        let p = plotRect
        return Double(low) + Double((x - p.minX) / max(p.width, 1)) * Double(high - low)
    }

    // MARK: Input

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        moveTX(to: event)
    }

    override func mouseDragged(with event: NSEvent) {
        moveTX(to: event)
    }

    /// The marker is centred on the pointer.
    private func moveTX(to event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let centre = hz(forX: p.x)
        let hz = FTx.clampTX(Int((centre - Double(ftxProtocol.signalWidthHz) / 2).rounded()), for: ftxProtocol)
        guard hz != txHz else { return }
        txHz = hz
        onTXChange?(hz)
    }

    override func keyDown(with event: NSEvent) {
        let step = event.modifierFlags.contains(.shift) ? 50 : 5
        switch event.specialKey {
        case .leftArrow?: nudgeTX(by: -step)
        case .rightArrow?: nudgeTX(by: step)
        default: super.keyDown(with: event)
        }
    }

    private func nudgeTX(by d: Int) {
        let hz = FTx.clampTX(txHz + d, for: ftxProtocol)
        guard hz != txHz else { return }
        txHz = hz
        onTXChange?(hz)
    }

    /// Shows the rows bitmap, scaled to its size.
    private final class RowsView: NSView {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func makeBackingLayer() -> CALayer {
            let layer = CALayer()
            layer.backgroundColor = NSColor.black.cgColor
            layer.contentsGravity = .resize
            layer.magnificationFilter = .linear
            layer.minificationFilter = .linear
            return layer
        }

        override var isOpaque: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    // MARK: Overlay

    /// Axis, slot lines and markers, over the rows.
    private final class Overlay: NSView {
        weak var owner: FTxWaterfallView?

        override var isFlipped: Bool { true }
        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }   // clicks go to the waterfall

        private static let utc: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "HH:mm:ss"
            return f
        }()

        override func draw(_ dirtyRect: NSRect) {
            guard let o = owner else { return }
            let p = o.plotRect
            drawSlots(o, p)
            drawMarkers(o, p)
            drawAxis(o)
        }

        private func drawAxis(_ o: FTxWaterfallView) {
            let strip = NSRect(x: 0, y: 0, width: bounds.width, height: o.axisHeight)
            o.axisBackgroundColor.setFill()
            strip.fill()
            let font = NSFont.monospacedDigitSystemFont(ofSize: o.axisFontSize, weight: .regular)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: o.axisTextColor]
            var hz = (o.low / 500 + 1) * 500
            if o.low % 500 == 0 { hz = o.low }
            while hz <= o.high {
                let x = o.x(forHz: Double(hz)).rounded()
                o.axisTextColor.withAlphaComponent(0.6).setFill()
                NSRect(x: x, y: o.axisHeight - 4, width: 1, height: 4).fill()
                if hz % 500 == 0, hz > o.low, hz < o.high {
                    let text = "\(hz)" as NSString
                    let size = text.size(withAttributes: attributes)
                    text.draw(at: NSPoint(x: x - size.width / 2, y: (o.axisHeight - 4 - size.height) / 2),
                              withAttributes: attributes)
                }
                hz += 100
            }
        }

        /// A line where a slot starts, with its time.
        private func drawSlots(_ o: FTxWaterfallView, _ p: NSRect) {
            let times = o.rowTimes
            let rows = min(o.visibleRows, times.count)
            guard rows > 1 else { return }
            let slot = o.ftxProtocol.slotSeconds
            let font = NSFont.monospacedDigitSystemFont(ofSize: o.axisFontSize, weight: .regular)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: o.slotTextColor]
            for i in 0..<(rows - 1) {
                let newer = times[i], older = times[i + 1]
                guard newer > 0, older > 0 else { break }
                let index = (newer / slot).rounded(.down)
                guard index != (older / slot).rounded(.down) else { continue }
                // Row i is the first of the slot: the line goes on its lower edge.
                let y = (p.minY + CGFloat(i + 1) / FTxWaterfallView.rowsPerPoint).rounded()
                guard y < p.maxY else { continue }
                o.slotLineColor.setFill()
                NSRect(x: p.minX, y: y, width: p.width, height: 1).fill()
                let label = Self.utc.string(from: Date(timeIntervalSince1970: index * slot)) as NSString
                let size = label.size(withAttributes: attributes)
                if y - size.height - 1 > p.minY {
                    label.draw(at: NSPoint(x: p.minX + 4, y: y - size.height - 1), withAttributes: attributes)
                }
            }
        }

        private func drawMarkers(_ o: FTxWaterfallView, _ p: NSRect) {
            let w = Double(o.ftxProtocol.signalWidthHz)
            if let rx = o.rxHz {
                let r = NSRect(x: o.x(forHz: Double(rx)), y: p.minY,
                               width: o.x(forHz: Double(rx) + w) - o.x(forHz: Double(rx)), height: p.height)
                o.rxFillColor.setFill()
                r.fill()
                o.rxBorderColor.setStroke()
                NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5)).stroke()
            }
            let tx = Double(o.txHz)
            let r = NSRect(x: o.x(forHz: tx), y: p.minY, width: o.x(forHz: tx + w) - o.x(forHz: tx), height: p.height)
            o.txFillColor.setFill()
            r.fill()
            o.txBorderColor.setStroke()
            NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }
}
