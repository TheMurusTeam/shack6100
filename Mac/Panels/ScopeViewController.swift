import AppKit
import ShackCore
import X6100Kit

/// Spectrum and waterfall.
///
/// XIB: ScopeViewController.xib
///   - spectrumView:  Custom View, class SpectrumView (upper part)
///   - waterfallView: Custom View, class WaterfallView (lower part)
///   - bandPlanView:  Custom View, class BandPlanView (optional; the
///                    stripe between them)
final class ScopeViewController: PanelViewController {
    @IBOutlet weak var spectrumView: SpectrumView?
    @IBOutlet weak var waterfallView: WaterfallView?
    @IBOutlet weak var bandPlanView: BandPlanView?

    override func viewDidLoad() {
        super.viewDidLoad()
        // When the panel gets shorter (digital apps) the spectrum and the
        // band plan stay on top at their height; the waterfall takes the rest.
        spectrumView?.autoresizingMask = [.width, .minYMargin]
        bandPlanView?.autoresizingMask = [.width, .minYMargin]
        waterfallView?.autoresizingMask = [.width, .height]
        spectrumView?.onTune = { [weak self] hz in self?.model.tune(to: hz) }
        spectrumView?.onStep = { [weak self] n in self?.model.step(by: n) }
        waterfallView?.onTune = { [weak self] hz in self?.model.tune(to: hz) }
        waterfallView?.onStep = { [weak self] n in self?.model.step(by: n) }
        waterfallView?.onSpotTune = { [weak self] hz in self?.model.tune(exactly: hz) }
        bandPlanView?.onTune = { [weak self] hz in self?.model.tune(to: hz) }
        bandPlanView?.onStep = { [weak self] n in self?.model.step(by: n) }
        // DX Cluster spots on the waterfall (not in fixed-frequency apps).
        DXClusterModel.shared.start()
        for name in [DXClusterModel.spotsChanged, AppModel.appKindChanged] {
            spotObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateSpots() }
            })
        }
        updateSpots()
        markersObserver = NotificationCenter.default.addObserver(forName: AppModel.scopeMarkersChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.spectrumView?.toneMarkers = AppModel.shared.scopeMarkers }
        }
    }

    private var markersObserver: NSObjectProtocol?
    private var spotObservers: [NSObjectProtocol] = []

    /// The span the spots were last chosen for.
    private var spotsSpan: ScopeGeometry?

    /// Only the spots in the span shown: the store keeps up to 2000 (RBN),
    /// and making a tag for each of them at every update stopped the main
    /// thread for a moment, about once a second.
    private func updateSpots() {
        let dx = DXClusterModel.shared
        guard dx.showSpots, !AppModel.shared.isFixedFrequencyApp else {
            waterfallView?.spotLabels = []
            return
        }
        let g = bandPlanView?.geometry
        spotsSpan = g
        let now = Date()
        let maxAge = dx.store.maxAge
        waterfallView?.spotLabels = dx.store.spots.compactMap { s in
            if let g, s.frequency < g.lower || s.frequency > g.upper { return nil }
            return SpotLabel(s, maxAge: maxAge, now: now)
        }
    }

    /// Where keyboard tuning (←/→) goes once connected.
    var preferredFirstResponder: NSView? { waterfallView }

    // MARK: RadioObserver

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        if case .disconnected = state {
            spectrumView?.clear()
            spectrumView?.filterRange = nil
            waterfallView?.filterRange = nil
            bandPlanView?.geometry = nil
        }
        if state.isConnected, let w = waterfallView { w.window?.makeFirstResponder(w) }
    }

    override func radioDidUpdateFrequency(_ radio: Radio) {
        spectrumView?.markerFrequency = radio.frequency
        waterfallView?.markerFrequency = radio.frequency
        updateFilterBand(radio)
    }

    override func radioDidUpdateMode(_ radio: Radio) {
        updateFilterBand(radio)
    }

    override func radioDidUpdateFilter(_ radio: Radio) {
        updateFilterBand(radio)
    }

    /// The RX filter around the dial, as the radio draws it.
    private func updateFilterBand(_ radio: Radio) {
        var range: ClosedRange<Int>?
        if let dial = radio.frequency, let mode = radio.mode, let edges = radio.filterEdges {
            range = edges.radioRange(dial: dial, mode: mode, pitch: radio.cwPitch)
        }
        spectrumView?.filterRange = range
        waterfallView?.filterRange = range
    }

    override func radio(_ radio: Radio, didReceive scope: ScopeFrame) {
        spectrumView?.show(scope)
        waterfallView?.add(scope)
        let g = ScopeGeometry(lower: scope.lowerEdge, upper: scope.upperEdge)
        bandPlanView?.geometry = g
        if g != spotsSpan { updateSpots() }          // tuned or zoomed: other spots
    }
}
