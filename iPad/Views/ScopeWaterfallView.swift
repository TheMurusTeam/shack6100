import UIKit
import ShackCore
import X6100Kit

/// Scrolling waterfall, newest row on top: the Mac's WaterfallView for
/// UIKit. The rows are kept by ShackCore's WaterfallHistory and shown as a
/// layer's contents, so the GPU does the scaling. Touch is handled by
/// ScopeViewController.
final class ScopeWaterfallView: UIView {
    var markerFrequency: Int? { didSet { if markerFrequency != oldValue { updateMarker() } } }
    /// Radio frequencies the RX filter lets through, drawn as a band.
    var filterRange: ClosedRange<Int>? { didSet { if filterRange != oldValue { updateMarker() } } }

    /// Colours of new rows: 0 = Gauss (the radio's default), 1 = Legacy.
    @IBInspectable var palette: Int = 0

    @IBInspectable var markerColor: UIColor = UIColor.systemRed.withAlphaComponent(0.7) {
        didSet { markerLayer.backgroundColor = markerColor.cgColor }
    }

    /// RX filter band over the waterfall (clear colour = not shown).
    @IBInspectable var filterColor: UIColor = UIColor(white: 1, alpha: 0.10) {
        didSet { filterLayer.backgroundColor = filterColor.cgColor }
    }

    /// The span of the latest frame, as the spectrum's (the rows' grid may
    /// lag it by up to a column and a half: WaterfallHistory moves it only
    /// past that, so a wobbling edge does not shake the waterfall).
    private(set) var geometry: ScopeGeometry?
    /// Hz the rows are drawn shifted by: a tune the frames do not show yet
    /// (ScopeViewController.updateShift). The rows move with the band;
    /// marker, filter and DX spots are placed in the span shifted.
    var displayOffset = 0 {
        didSet {
            guard displayOffset != oldValue else { return }
            placeImage()
            updateMarker()
        }
    }
    /// The span drawn: the latest frame's, shifted by `displayOffset` (the
    /// same as the spectrum's, so the two markers line up; 2026-12-06).
    var displayGeometry: ScopeGeometry? {
        geometry.map { ScopeGeometry(lower: $0.lower + displayOffset, upper: $0.upper + displayOffset) }
    }
    private let history = WaterfallHistory(historyRows: 512)
    /// History rows per point of height: the speed of the waterfall, the
    /// same as on the Mac whatever the view's height.
    private static let rowsPerPoint: CGFloat = 512 / 295
    private var shownRows = 0

    /// DX Cluster spots over the top of the waterfall.
    let spotsView = SpotLabelsView()
    var spotLabels: [SpotLabel] {
        get { spotsView.labels }
        set { spotsView.labels = newValue }
    }

    private let imageLayer = CALayer()
    private let markerLayer = CALayer()
    private let filterLayer = CALayer()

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
        isOpaque = true
        clipsToBounds = true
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
        spotsView.frame = bounds
        spotsView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(spotsView)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeImage()
        if visibleRows != shownRows, history.columns > 0 { updateImage() }
        updateMarker()
    }

    /// The rows' image placed on the span drawn: its grid's lower edge
    /// against the span's (the grid's lag, and `displayOffset`).
    private func placeImage() {
        var dx: CGFloat = 0
        if let grid = history.geometry, let d = displayGeometry, grid.span > 0 {
            dx = CGFloat(grid.lower - d.lower) / CGFloat(grid.span) * bounds.width
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds.offsetBy(dx: dx, dy: 0)
        CATransaction.commit()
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
        shownRows = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = nil
        markerLayer.isHidden = true
        filterLayer.isHidden = true
        CATransaction.commit()
    }

    private func updateImage() {
        let rows = visibleRows
        guard let image = history.image(rows: rows) else { return }
        shownRows = rows
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image
        CATransaction.commit()
    }

    private func updateMarker() {
        let geometry = displayGeometry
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
}
