import AppKit
import ShackCore
import X6100Kit

/// Scrolling waterfall: newest row on top. The rows are kept by
/// `WaterfallHistory` (ShackCore: one pixel per scope bin, shifted sideways
/// when the radio is tuned) and shown as a layer's contents, so the GPU
/// does the scaling. The span drawn is the latest frame's, as the
/// spectrum's: the rows' grid may lag it by up to a column and a half
/// (WaterfallHistory moves it only past that, so a wobbling edge does not
/// shake the waterfall), and the image is moved by that lag (2026-12-06:
/// before, marker, filter and rows sat a little beside the spectrum's).
final class WaterfallView: NSView {
    var onTune: ((Int) -> Void)?
    var onStep: ((Int) -> Void)?
    var markerFrequency: Int? { didSet { if markerFrequency != oldValue { updateMarker() } } }
    /// Radio frequencies the RX filter lets through, drawn as a band.
    var filterRange: ClosedRange<Int>? { didSet { if filterRange != oldValue { updateMarker() } } }

    /// Colours of new rows: 0 = Gauss (the radio's default), 1 = Legacy.
    @IBInspectable var palette: Int = 0

    /// Style, adjustable in the XIB (Attributes inspector).
    @IBInspectable var markerColor: NSColor = NSColor.systemRed.withAlphaComponent(0.7) {
        didSet { markerLayer.backgroundColor = markerColor.cgColor }
    }

    /// RX filter band over the waterfall (clear colour = not shown).
    @IBInspectable var filterColor: NSColor = NSColor(calibratedWhite: 1, alpha: 0.10) {
        didSet { filterLayer.backgroundColor = filterColor.cgColor }
    }

    /// The span drawn: the latest frame's.
    private(set) var geometry: ScopeGeometry?
    private let history = WaterfallHistory(historyRows: 512)
    /// The rows' image, placed on `geometry` by the grid's lag.
    private let imageLayer = CALayer()
    /// History rows per point of height: the speed of the waterfall. Kept
    /// the same whatever the view's height (the PHONE layout, 295 pt,
    /// shows all 512 rows; a shorter one shows only the newest), so a
    /// shorter waterfall does not scroll slower.
    private static let rowsPerPoint: CGFloat = 512 / 295
    private let markerLayer = CALayer()
    /// DX Cluster spots over the top of the waterfall (click: tune there).
    private let spotsView = SpotLabelsView()
    /// A click on a spot: its exact frequency (not rounded to the step).
    var onSpotTune: ((Int) -> Void)?
    var spotLabels: [SpotLabel] {
        get { spotsView.labels }
        set { spotsView.labels = newValue }
    }
    private let filterLayer = CALayer()
    private var stepper = ScrollStepper()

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
        layerContentsRedrawPolicy = .never
        spotsView.frame = bounds
        spotsView.autoresizingMask = [.width, .height]
        spotsView.onTune = { [weak self] hz in self?.onSpotTune?(hz) }
        addSubview(spotsView)
    }

    override func makeBackingLayer() -> CALayer {
        let layer = CALayer()
        layer.backgroundColor = NSColor.black.cgColor
        layer.masksToBounds = true
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .linear
        imageLayer.minificationFilter = .linear
        layer.addSublayer(imageLayer)
        filterLayer.backgroundColor = filterColor.cgColor
        filterLayer.isHidden = true
        layer.addSublayer(filterLayer)
        markerLayer.backgroundColor = markerColor.cgColor
        markerLayer.isHidden = true
        layer.addSublayer(markerLayer)
        return layer
    }

    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        placeImage()
        updateMarker()
    }

    /// The image's grid against the span drawn.
    private func placeImage() {
        var dx: CGFloat = 0
        if let grid = history.geometry, let g = geometry, grid.span > 0 {
            dx = CGFloat(grid.lower - g.lower) / CGFloat(grid.span) * bounds.width
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds.offsetBy(dx: dx, dy: 0)
        CATransaction.commit()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let rowsBefore = visibleRows
        super.setFrameSize(newSize)
        if visibleRows != rowsBefore, history.columns > 0 { updateImage() }
        placeImage()
    }

    /// How many of the newest rows fill the view.
    private var visibleRows: Int {
        min(history.historyRows, max(1, Int((bounds.height * Self.rowsPerPoint).rounded())))
    }

    // MARK: Data

    func add(_ frame: ScopeFrame) {
        history.palette = palette
        history.add(frame)
        geometry = ScopeGeometry(lower: frame.lowerEdge, upper: frame.upperEdge)
        updateImage()
        placeImage()
        updateMarker()
    }

    func clear() {
        history.clear()
        geometry = nil
        spotsView.geometry = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = nil
        markerLayer.isHidden = true
        filterLayer.isHidden = true
        CATransaction.commit()
    }

    private func updateImage() {
        guard let image = history.image(rows: visibleRows) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image
        CATransaction.commit()
    }

    private func updateMarker() {
        spotsView.geometry = geometry
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let g = geometry, let m = markerFrequency, let x = g.x(for: m, width: bounds.width) {
            markerLayer.frame = CGRect(x: x.rounded(), y: 0, width: 1, height: bounds.height)
            markerLayer.isHidden = false
        } else {
            markerLayer.isHidden = true
        }
        if let g = geometry, let r = filterRange, let band = g.band(r, width: bounds.width) {
            filterLayer.frame = CGRect(x: band.lowerBound, y: 0, width: band.upperBound - band.lowerBound, height: bounds.height)
            filterLayer.isHidden = false
        } else {
            filterLayer.isHidden = true
        }
        CATransaction.commit()
    }

    // MARK: Input

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let g = geometry else { return }
        let p = convert(event.locationInWindow, from: nil)
        onTune?(g.frequency(atX: p.x, width: bounds.width))
    }

    override func scrollWheel(with event: NSEvent) {
        let steps = stepper.steps(for: event)
        if steps != 0 { onStep?(steps) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow?: onStep?(-1)
        case .rightArrow?: onStep?(1)
        default: super.keyDown(with: event)
        }
    }
}

