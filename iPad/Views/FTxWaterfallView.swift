import UIKit
import ShackCore
import X6100Kit

/// Waterfall of the FT8/FT4/FT2 app, as the Mac's FTxWaterfallView: audio
/// Hz across (`low`…`high`), newest row on top, from the app's own
/// analysis of the receive audio (X6100Kit AudioWaterfall). On it:
///
/// - the frequency axis along the top;
/// - a line at the start of every slot, with its UTC time;
/// - the TX marker (as wide as the signal): tap or drag to move it;
/// - the RX marker (green), on the DX station: shown only.
///
/// Style adjustable in the XIB (Attributes inspector), if the view is
/// placed in one.
final class FTxWaterfallView: UIView {
    /// The user moved the TX marker (lowest tone, Hz).
    var onTXChange: ((Int) -> Void)?

    var low = FTx.shownLow { didSet { overlay.setNeedsDisplay() } }
    var high = FTx.shownHigh { didSet { overlay.setNeedsDisplay() } }
    var ftxProtocol: FTxProtocol = .ft8 { didSet { overlay.setNeedsDisplay() } }
    var txHz: Int = FTx.defaultTXHz { didSet { if txHz != oldValue { overlay.setNeedsDisplay() } } }
    var rxHz: Int? { didSet { if rxHz != oldValue { overlay.setNeedsDisplay() } } }

    /// Colours of the rows: 0 = Gauss (the radio's default), 1 = Legacy.
    @IBInspectable var palette: Int = 0
    @IBInspectable var axisHeight: CGFloat = 18 { didSet { setNeedsLayout() } }
    @IBInspectable var axisFontSize: CGFloat = 11 { didSet { overlay.setNeedsDisplay() } }
    @IBInspectable var axisTextColor: UIColor = UIColor(white: 0.75, alpha: 1) { didSet { overlay.setNeedsDisplay() } }
    @IBInspectable var axisBackgroundColor: UIColor = .black { didSet { overlay.setNeedsDisplay() } }
    @IBInspectable var txFillColor: UIColor = UIColor.systemRed.withAlphaComponent(0.30) { didSet { overlay.setNeedsDisplay() } }
    @IBInspectable var txBorderColor: UIColor = UIColor(white: 1, alpha: 0.6) { didSet { overlay.setNeedsDisplay() } }
    @IBInspectable var rxFillColor: UIColor = UIColor.systemGreen.withAlphaComponent(0.30) { didSet { overlay.setNeedsDisplay() } }
    @IBInspectable var rxBorderColor: UIColor = UIColor.systemGreen.withAlphaComponent(0.8) { didSet { overlay.setNeedsDisplay() } }
    @IBInspectable var slotLineColor: UIColor = UIColor(white: 1, alpha: 0.35) { didSet { overlay.setNeedsDisplay() } }
    @IBInspectable var slotTextColor: UIColor = UIColor(white: 1, alpha: 0.75) { didSet { overlay.setNeedsDisplay() } }

    /// Rows per point of height (2: one row per pixel on Retina). At 15
    /// rows a second, 150 pt show 20 s.
    static let rowsPerPoint: CGFloat = 2
    private let historyRows = 1200
    private var columns = 0
    private var pixels: [UInt32] = []
    /// Time (s since 1970) of each history row, newest first.
    private var rowTimes: [Double] = []
    /// The rows, as its layer's contents (the GPU scales them).
    private let rowsView = UIView()
    private let overlay = Overlay()
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let black = WaterfallPalette.pack(r: 0, g: 0, b: 0)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        backgroundColor = .black
        clipsToBounds = true
        rowsView.isUserInteractionEnabled = false
        rowsView.backgroundColor = .black
        rowsView.layer.contentsGravity = .resize
        rowsView.layer.magnificationFilter = .linear
        rowsView.layer.minificationFilter = .linear
        addSubview(rowsView)
        overlay.owner = self
        overlay.isUserInteractionEnabled = false
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.contentMode = .redraw
        addSubview(overlay)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(touched(_:))))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(touched(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    /// Where the rows go, below the axis.
    var plotRect: CGRect {
        CGRect(x: 0, y: axisHeight, width: bounds.width, height: max(bounds.height - axisHeight, 1))
    }

    /// Columns the analysis should compute: one per point of width.
    var plotColumns: Int { max(Int(plotRect.width.rounded()), 2) }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rowsView.frame = plotRect
        overlay.frame = bounds
        CATransaction.commit()
        updateImage()
        overlay.setNeedsDisplay()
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
                columns = n
                pixels = [UInt32](repeating: Self.black, count: n * historyRows)
                rowTimes = [Double](repeating: 0, count: historyRows)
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
        overlay.setNeedsDisplay()
    }

    func clear() {
        columns = 0
        pixels = []
        rowTimes = []
        rowsView.layer.contents = nil
        overlay.setNeedsDisplay()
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
        rowsView.layer.contents = image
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

    // MARK: Touch

    /// The marker is centred on the finger.
    @objc private func touched(_ g: UIGestureRecognizer) {
        let centre = hz(forX: g.location(in: self).x)
        let hz = FTx.clampTX(Int((centre - Double(ftxProtocol.signalWidthHz) / 2).rounded()), for: ftxProtocol)
        guard hz != txHz else { return }
        txHz = hz
        onTXChange?(hz)
    }

    // MARK: Overlay

    /// Axis, slot lines and markers, over the rows.
    private final class Overlay: UIView {
        weak var owner: FTxWaterfallView?

        private static let utc: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "HH:mm:ss"
            return f
        }()

        override func draw(_ rect: CGRect) {
            guard let o = owner else { return }
            let p = o.plotRect
            drawSlots(o, p)
            drawMarkers(o, p)
            drawAxis(o)
        }

        private func drawAxis(_ o: FTxWaterfallView) {
            o.axisBackgroundColor.setFill()
            UIBezierPath(rect: CGRect(x: 0, y: 0, width: bounds.width, height: o.axisHeight)).fill()
            let font = UIFont.monospacedDigitSystemFont(ofSize: o.axisFontSize, weight: .regular)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: o.axisTextColor]
            var hz = (o.low / 500 + 1) * 500
            if o.low % 500 == 0 { hz = o.low }
            while hz <= o.high {
                let x = o.x(forHz: Double(hz)).rounded()
                o.axisTextColor.withAlphaComponent(0.6).setFill()
                UIBezierPath(rect: CGRect(x: x, y: o.axisHeight - 4, width: 1, height: 4)).fill()
                if hz % 500 == 0, hz > o.low, hz < o.high {
                    let text = "\(hz)" as NSString
                    let size = text.size(withAttributes: attributes)
                    text.draw(at: CGPoint(x: x - size.width / 2, y: (o.axisHeight - 4 - size.height) / 2),
                              withAttributes: attributes)
                }
                hz += 100
            }
        }

        /// A line where a slot starts, with its time.
        private func drawSlots(_ o: FTxWaterfallView, _ p: CGRect) {
            let times = o.rowTimes
            let rows = min(o.visibleRows, times.count)
            guard rows > 1 else { return }
            let slot = o.ftxProtocol.slotSeconds
            let font = UIFont.monospacedDigitSystemFont(ofSize: o.axisFontSize, weight: .regular)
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
                UIBezierPath(rect: CGRect(x: p.minX, y: y, width: p.width, height: 1)).fill()
                let label = Self.utc.string(from: Date(timeIntervalSince1970: index * slot)) as NSString
                let size = label.size(withAttributes: attributes)
                if y - size.height - 1 > p.minY {
                    label.draw(at: CGPoint(x: p.minX + 4, y: y - size.height - 1), withAttributes: attributes)
                }
            }
        }

        private func drawMarkers(_ o: FTxWaterfallView, _ p: CGRect) {
            let w = Double(o.ftxProtocol.signalWidthHz)
            func marker(_ hz: Double, fill: UIColor, border: UIColor) {
                let r = CGRect(x: o.x(forHz: hz), y: p.minY, width: o.x(forHz: hz + w) - o.x(forHz: hz), height: p.height)
                fill.setFill()
                UIBezierPath(rect: r).fill()
                border.setStroke()
                UIBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5)).stroke()
            }
            if let rx = o.rxHz { marker(Double(rx), fill: o.rxFillColor, border: o.rxBorderColor) }
            marker(Double(o.txHz), fill: o.txFillColor, border: o.txBorderColor)
        }
    }
}
