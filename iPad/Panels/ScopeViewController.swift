import UIKit
import ShackCore
import X6100Kit

/// Spectrum and waterfall, for touch:
///   - tap: tune there (rounded to the step);
///   - drag sideways: move the band under the finger, like a dial;
///   - pinch: the scope zoom (×1, ×2, ×4, ×8), spread to zoom in;
///   - tap on a DX spot's tag: tune exactly to it;
///   - long press on the band plan: what is there (the Mac's tooltip).
/// The DX Cluster spots show over the waterfall (not in fixed-frequency
/// apps), as on the Mac.
///
/// XIB: ScopeViewController.xib (File's Owner: ScopeViewController)
///   - spectrumView:  View, class ScopeSpectrumView (upper part)
///   - bandPlanView:  View, class BandPlanView (the stripe between them)
///   - waterfallView: View, class ScopeWaterfallView (the rest)
/// Embedded by the screens that show the scope (PHONE now, the apps later).
@MainActor
final class ScopeViewController: UIViewController, RadioObserver {
    @IBOutlet private var spectrumView: ScopeSpectrumView!
    @IBOutlet private var waterfallView: ScopeWaterfallView!
    @IBOutlet private var bandPlanView: BandPlanView!

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// Where a drag started: the dial, and the span under the width.
    private var dragStart: (frequency: Int, span: Int, width: CGFloat)?
    /// The zoom when a pinch started, and the last one asked for.
    private var pinchStartZoom = 1
    private var pinchZoom = 1
    private var markersObserver: NSObjectProtocol?
    private var spotObservers: [NSObjectProtocol] = []
    /// The span the spots were last chosen for.
    private var spotsSpan: ScopeGeometry?
    /// The last frame's span, centred on the dial it was taken at.
    private var frameSpan: ScopeGeometry?
    /// Hz the frames are drawn shifted by (see `updateShift`).
    private var shiftHz = 0
    /// Dial minus frame centre once the frames have caught up (0 when the
    /// frames are centred on the dial), and when the dial last moved.
    private var settledOffset = 0
    private var lastTune = Date.distantPast
    /// Where a drag wants the dial (see `pursue`), and when the radio was
    /// last told.
    private var dragTarget: Int?
    private var lastSent = Date.distantPast
    private var pursueScheduled = false
    /// At most so many tunes a second while dragging: each one is a command
    /// to the radio, and too many slow its scope frames down.
    private static let tunesPerSecond = 15.0
    /// How far (share of the span) the dial may run ahead of the frames.
    private static let lead = 0.4

    override func viewDidLoad() {
        super.viewDidLoad()
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        for g in [tap, pan, pinch] { view.addGestureRecognizer(g) }
        bandPlanView.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(bandPlanPressed(_:))))

        markersObserver = NotificationCenter.default.addObserver(
            forName: AppModel.scopeMarkersChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.spectrumView.toneMarkers = AppModel.shared.scopeMarkers }
        }
        spectrumView.toneMarkers = model.scopeMarkers
        DXClusterModel.shared.start()
        for name in [DXClusterModel.spotsChanged, AppModel.appKindChanged] {
            spotObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateSpots() }
            })
        }
        updateSpots()
        radio.addObserver(self)
        if let frame = radio.lastScope { show(frame) }
        updateMarkers()
    }

    // MARK: Touch

    /// The geometry under a point: the waterfall's grid or the spectrum's
    /// frame, and that view's width.
    private func geometry(at p: CGPoint) -> (ScopeGeometry, CGFloat, CGFloat)? {
        let inWaterfall = waterfallView.frame.contains(p)
        let v: UIView = inWaterfall ? waterfallView : spectrumView
        guard let g = (inWaterfall ? waterfallView.displayGeometry : spectrumView.displayGeometry)
                ?? spectrumView.displayGeometry ?? waterfallView.displayGeometry else { return nil }
        return (g, view.convert(p, to: v).x, v.bounds.width)
    }

    @objc private func bandPlanPressed(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, presentedViewController == nil,
              let text = bandPlanView.details(atX: press.location(in: bandPlanView).x) else { return }
        let popover = TextPopoverController(text: text)
        presentPopover(popover, from: bandPlanView)
        // Pointing at the finger, not at the middle of the stripe.
        let p = press.location(in: bandPlanView)
        popover.popoverPresentationController?.sourceRect = CGRect(x: p.x, y: 0, width: 1, height: bandPlanView.bounds.height)
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let spots = waterfallView.spotsView
        if let hz = spots.spot(at: tap.location(in: spots)) {
            model.tune(exactly: hz)
            return
        }
        guard let (g, x, width) = geometry(at: tap.location(in: view)) else { return }
        dragTarget = nil
        model.tune(to: g.frequency(atX: x, width: width))
    }

    /// Finger right: the band follows it, so the dial goes down.
    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            guard let f = radio.frequency, let g = spectrumView.geometry ?? waterfallView.geometry,
                  view.bounds.width > 0 else { return }
            dragStart = (f, g.span, view.bounds.width)
        case .changed:
            guard let start = dragStart else { return }
            let dx = Double(pan.translation(in: view).x)
            dragTarget = start.frequency - Int((dx / Double(start.width) * Double(start.span)).rounded())
            pursue()
        default:
            dragStart = nil                             // the dial still goes where the finger left it
        }
    }

    /// Towards `dragTarget`: at most `tunesPerSecond` commands, and never
    /// more than `lead` of the span ahead of the frames shown, so the band
    /// drawn shifted never runs out (a fast drag, or a finger past the
    /// scope's edge, made the frames lag and the picture jump). Called again
    /// at each frame until the dial is there.
    private func pursue() {
        guard let target = dragTarget, !model.isFixedFrequencyApp else { dragTarget = nil; return }
        let wait = 1 / Self.tunesPerSecond - Date().timeIntervalSince(lastSent)
        if wait > 0 {
            guard !pursueScheduled else { return }
            pursueScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                MainActor.assumeIsolated {
                    self?.pursueScheduled = false
                    self?.pursue()
                }
            }
            return
        }
        var next = target
        if let g = frameSpan, g.span > 0 {
            let centre = (g.lower + g.upper) / 2 + settledOffset
            let limit = Int(Double(g.span) * Self.lead)
            next = min(max(target, centre - limit), centre + limit)
        }
        if model.snap(next) != radio.frequency {
            model.tune(to: next)
            lastSent = Date()
        }
        if next == target, dragStart == nil { dragTarget = nil }   // there, finger up
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            pinchStartZoom = radio.scopeZoom ?? spectrumZoom ?? 1
            pinchZoom = pinchStartZoom
        case .changed:
            let wanted = ScopeZoom.validate(Int((Double(pinchStartZoom) * Double(pinch.scale)).rounded()))
            if wanted != pinchZoom {
                pinchZoom = wanted
                radio.setScopeZoom(wanted)
            }
        default:
            break
        }
    }

    /// The zoom of the frames shown, when the radio has not said it yet.
    private var spectrumZoom: Int? {
        radio.lastScope.flatMap { ScopeZoom.zoom(of: $0) }
    }

    // MARK: Display

    /// Only the spots in the span shown (the store keeps up to 2000).
    private func updateSpots() {
        let dx = DXClusterModel.shared
        guard dx.showSpots, !model.isFixedFrequencyApp else {
            waterfallView.spotLabels = []
            return
        }
        let g = spectrumView.displayGeometry
        spotsSpan = g
        let now = Date()
        let maxAge = dx.store.maxAge
        waterfallView.spotLabels = dx.store.spots.compactMap { s in
            if let g, s.frequency < g.lower || s.frequency > g.upper { return nil }
            return SpotLabel(s, maxAge: maxAge, now: now)
        }
    }

    private func show(_ frame: ScopeFrame) {
        let g = ScopeGeometry(lower: frame.lowerEdge, upper: frame.upperEdge)
        bandPlanView.geometry = g
        spectrumView.show(frame)
        waterfallView.add(frame)
        frameSpan = g
        // A frame well after the last tune is where the radio centres them.
        if let f = radio.frequency, Date().timeIntervalSince(lastTune) > 0.7 {
            settledOffset = f - (g.lower + g.upper) / 2
        }
        updateShift()
        if dragTarget != nil { pursue() }               // the frames moved: the dial may go on
    }

    /// The radio's frames are centred on the dial, but they come a moment
    /// after a tune: until they do, the scope is drawn for the dial already
    /// changed (the frames' span shifted by it). What is known draws in
    /// full: frequency grid and labels, band plan, DX spots, filter, dial
    /// marker (still); the radio's spectrum line and waterfall rows move with
    /// the band, the part not received yet stays empty. Back to no shift when
    /// the frames follow.
    private func updateShift() {
        var d = 0
        if let g = frameSpan, g.span > 0, let f = radio.frequency, radio.state.isConnected {
            let off = f - (g.lower + g.upper) / 2 - settledOffset
            if abs(off) < g.span { d = off }            // beyond: nothing of the frame is in view
        }
        spectrumView.displayOffset = d
        waterfallView.displayOffset = d
        bandPlanView.geometry = frameSpan.map { ScopeGeometry(lower: $0.lower + d, upper: $0.upper + d) }
        guard d != shiftHz else { return }
        shiftHz = d
        updateSpots()                                   // the spots of the span drawn
    }

    private func updateMarkers() {
        spectrumView.markerFrequency = radio.frequency
        waterfallView.markerFrequency = radio.frequency
        let range = radio.rxFilterRange
        spectrumView.filterRange = range
        waterfallView.filterRange = range
    }

    // MARK: RadioObserver

    func radio(_ radio: Radio, didChangeState state: TransportState) {
        if case .disconnected = state {
            spectrumView.clear()
            waterfallView.clear()
            bandPlanView.geometry = nil
            frameSpan = nil
            updateShift()
        }
        updateMarkers()
    }

    func radioDidUpdateFrequency(_ radio: Radio) {
        lastTune = Date()
        updateMarkers()
        updateShift()
    }
    func radioDidUpdateMode(_ radio: Radio) { updateMarkers() }
    func radioDidUpdateFilter(_ radio: Radio) { updateMarkers() }

    func radio(_ radio: Radio, didReceive scope: ScopeFrame) {
        show(scope)
        if spectrumView.displayGeometry != spotsSpan { updateSpots() }    // tuned or zoomed: other spots
    }
}
