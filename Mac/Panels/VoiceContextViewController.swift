import AppKit
import ShackCore
import X6100Kit

/// Context panel of the Voice app: the AF scopes, as on the radio
/// (oscilloscope on the left, AF spectrum on the right) of the audio being
/// heard on the Mac.
///
/// On the left, an info frame with tabs (a segmented control over a
/// tabless tab view): the DX Cluster options (spots on the waterfall,
/// DXClusterModel) and the band conditions; the last tab chosen comes
/// back at the next start.
///
/// XIB: VoiceContextViewController.xib
///   - oscilloscopeView: Custom View, class AFOscilloscopeView
///   - spectrumView:     Custom View, class AFSpectrumView
///   - dxShowCheckbox:   Check → dxShowChanged(_:)
///   - dxClusterCheckbox, dxRBNCWCheckbox, dxRBNDigitalCheckbox:
///                       Check → dxSourceChanged(_:)
///   - dxNodePopup:      NSPopUpButton → dxNodeChosen(_:)  (filled in code:
///                       the nodes, Add Node…, Remove Node)
///   - dxAgePopup:       NSPopUpButton → dxAgeChosen(_:)   (filled in code)
///   - Clear button      → dxClear(_:)
///   - dxStatusLabel:    Label, the feeds' state
///   - bandConditionsView: Custom View, class BandConditionsView (N0NBH's
///                       HF conditions, day or night at the locator)
///   - infoTabs:         NSSegmentedControl → infoTabChosen(_:): one segment
///                       per tab, in the tab view's order
///   - infoTabView:      NSTabView, tabless; items' identifiers "dx",
///                       "activity", "bands", "muf", "iono", "spacewx"
///   - mufView:          Custom View, class MUFMapView (KC2G's ionosondes)
///   - ionosphereView:   Custom View, class IonosphereMapView (BoM's foF2 map)
///   - spaceWeatherView: Custom View, class SpaceWeatherView (NOAA SWPC)
///   - activityView:     Custom View, class BandActivityView (the spots per
///                       band and continent)
/// All outlets are optional.
///
/// The AF scopes: one above the other, as in the XIB, stretching with the
/// window; when the window is wide enough for each to be at least as wide
/// as in the XIB side by side, they stand side by side (oscilloscope
/// left), as tall as the info frame, equal widths (`layOutScopes`).
final class VoiceContextViewController: PanelViewController {
    @IBOutlet weak var oscilloscopeView: AFOscilloscopeView?
    @IBOutlet weak var spectrumView: AFSpectrumView?
    @IBOutlet weak var dxShowCheckbox: NSButton?
    @IBOutlet weak var dxClusterCheckbox: NSButton?
    @IBOutlet weak var dxRBNCWCheckbox: NSButton?
    @IBOutlet weak var dxRBNDigitalCheckbox: NSButton?
    @IBOutlet weak var dxNodePopup: NSPopUpButton?
    @IBOutlet weak var dxAgePopup: NSPopUpButton?
    @IBOutlet weak var dxStatusLabel: NSTextField?
    @IBOutlet weak var bandConditionsView: BandConditionsView?
    @IBOutlet weak var infoTabs: NSSegmentedControl?
    @IBOutlet weak var infoTabView: NSTabView?
    @IBOutlet weak var mufView: MUFMapView?
    @IBOutlet weak var ionosphereView: IonosphereMapView?
    @IBOutlet weak var spaceWeatherView: SpaceWeatherView?
    @IBOutlet weak var activityView: BandActivityView?
    private var conditionsTimer: Timer?

    private var dxObservers: [NSObjectProtocol] = []
    private var dx: DXClusterModel { DXClusterModel.shared }

    private let analyzer = AFAnalyzer()
    /// The radio renders its AF scopes every 50 ms; the scale follows the
    /// signal at the same speed only at the same rate.
    private static let frameInterval = 0.05
    private var showing = false

    /// The XIB's scope layout: left edge, width of each, gap between.
    private var scopeX: CGFloat = 0
    private var scopeWidth: CGFloat = 0
    private var scopeGap: CGFloat = 4

    override func viewDidLoad() {
        super.viewDidLoad()
        if let o = oscilloscopeView?.frame, let s = spectrumView?.frame {
            scopeX = o.minX
            scopeWidth = o.width
            scopeGap = max(0, o.minY - s.maxY)
        }
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layOutScopes),
                                               name: NSView.frameDidChangeNotification, object: view)
        // Coming from another app: the mode and filter of the band (USB/LSB
        // 100–3000 on an amateur or CB band, AM 0–3000 elsewhere); then the
        // user's. Not at connection.
        AppModel.shared.session.enterPhone()
        let timer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                self.render()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        clear()
        setUpDXCluster()
        setUpBandConditions()
        setUpInfoTabs()
    }

    // MARK: Info tabs

    private static let infoTabKey = "PhoneInfoTab"

    private func setUpInfoTabs() {
        guard let tv = infoTabView else { return }
        let saved = UserDefaults.standard.string(forKey: Self.infoTabKey) ?? "bands"
        let i = tv.tabViewItems.firstIndex { ($0.identifier as? String) == saved } ?? tv.tabViewItems.count - 1
        showInfoTab(i)
    }

    @IBAction func infoTabChosen(_ sender: NSSegmentedControl) {
        showInfoTab(sender.selectedSegment)
        if let id = infoTabView?.selectedTabViewItem?.identifier as? String {
            UserDefaults.standard.set(id, forKey: Self.infoTabKey)
        }
    }

    private func showInfoTab(_ i: Int) {
        guard let tv = infoTabView, tv.tabViewItems.indices.contains(i) else { return }
        tv.selectTabViewItem(at: i)
        infoTabs?.selectedSegment = i
        updateActivity()
    }

    // MARK: Band conditions

    private func setUpBandConditions() {
        SolarConditionsModel.shared.start()
        IonosondeModel.shared.start()
        IonosphereMapModel.shared.start()
        SpaceWeatherModel.shared.start()
        for name in [SolarConditionsModel.changed, IonosondeModel.changed, IonosphereMapModel.changed,
                     SpaceWeatherModel.changed] {
            dxObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateBandConditions() }
            })
        }
        // Day/night and the time of the next change move on by themselves.
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.bandConditionsView?.needsDisplay = true
                self?.mufView?.needsDisplay = true       // night shading, ages
                self?.ionosphereView?.needsDisplay = true
            }
        }
        RunLoop.main.add(t, forMode: .common)
        conditionsTimer = t
        updateBandConditions()
    }

    private func updateBandConditions() {
        let m = SolarConditionsModel.shared
        bandConditionsView?.conditions = m.conditions
        bandConditionsView?.error = m.conditions == nil ? m.error : nil
        bandConditionsView?.locator = radio.station?.locator ?? ""
        let iono = IonosondeModel.shared
        mufView?.stations = iono.stations
        mufView?.error = iono.error
        mufView?.locator = radio.station?.locator ?? ""
        let im = IonosphereMapModel.shared
        ionosphereView?.map = im.map
        ionosphereView?.made = im.made
        ionosphereView?.error = im.error
        ionosphereView?.locator = radio.station?.locator ?? ""
        let sw = SpaceWeatherModel.shared
        spaceWeatherView?.kp = sw.kp
        spaceWeatherView?.xray = sw.xray
        spaceWeatherView?.scales = sw.scales
        spaceWeatherView?.flux = sw.flux
        spaceWeatherView?.windSpeed = sw.windSpeed
        spaceWeatherView?.bz = sw.bz
        spaceWeatherView?.absorption = sw.absorption
        spaceWeatherView?.locator = radio.station?.locator ?? ""
        spaceWeatherView?.error = sw.hasData ? nil : sw.error
    }

    override func radioDidUpdateStation(_ radio: Radio) {
        updateBandConditions()
    }

    /// Stacked or side by side, for the panel's current width.
    @objc private func layOutScopes() {
        guard let o = oscilloscopeView, let s = spectrumView, scopeWidth > 0 else { return }
        let b = view.bounds
        let total = b.width - scopeX
        let half = ((total - scopeGap) / 2).rounded(.down)
        if half >= scopeWidth {
            o.frame = NSRect(x: scopeX, y: 0, width: half, height: b.height)
            s.frame = NSRect(x: b.width - half, y: 0, width: half, height: b.height)
        } else {
            let h = ((b.height - scopeGap) / 2).rounded(.down)
            o.frame = NSRect(x: scopeX, y: b.height - h, width: total, height: h)
            s.frame = NSRect(x: scopeX, y: 0, width: total, height: h)
        }
        o.needsDisplay = true
        s.needsDisplay = true
    }

    override func panelWillClose() {
        AppModel.shared.session.exit()
        for o in dxObservers { NotificationCenter.default.removeObserver(o) }
        dxObservers = []
        conditionsTimer?.invalidate()
        conditionsTimer = nil
    }

    // MARK: DX Cluster

    private func setUpDXCluster() {
        DXClusterModel.shared.start()
        dxStatusLabel?.maximumNumberOfLines = 6
        dxStatusLabel?.lineBreakMode = .byTruncatingTail
        dxShowCheckbox?.toolTip = "Callsigns spotted on the DX Cluster, on the waterfall at their frequency. Click one to tune there."
        dxClusterCheckbox?.toolTip = "Spots from a DX Cluster node (people)"
        dxRBNCWCheckbox?.toolTip = "Reverse Beacon Network: CW and RTTY stations heard by skimmers"
        dxRBNDigitalCheckbox?.toolTip = "Reverse Beacon Network: FT8 stations heard by skimmers"
        if let p = dxAgePopup {
            p.removeAllItems()
            for m in DXClusterModel.ages {
                p.addItem(withTitle: "Last \(m) min")
                p.lastItem?.tag = m
            }
        }
        fillNodePopup()
        for name in [DXClusterModel.stateChanged, DXClusterModel.spotsChanged] {
            dxObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncDXCluster() }
            })
        }
        syncDXCluster()
    }

    private func fillNodePopup() {
        guard let p = dxNodePopup else { return }
        p.removeAllItems()
        for (i, n) in dx.nodes.enumerated() {
            p.addItem(withTitle: "\(n.name)  \(n.address)")
            p.lastItem?.tag = i
        }
        p.menu?.addItem(.separator())
        p.addItem(withTitle: "Add Node…")
        p.lastItem?.tag = -1
        p.addItem(withTitle: "Remove This Node")
        p.lastItem?.tag = -2
        p.lastItem?.isEnabled = dx.nodes.count > 1
        p.autoenablesItems = false
        p.selectItem(withTag: dx.nodeIndex)
    }

    private func syncDXCluster() {
        dxShowCheckbox?.state = dx.showSpots ? .on : .off
        dxClusterCheckbox?.state = dx.useCluster ? .on : .off
        dxRBNCWCheckbox?.state = dx.useRBNCW ? .on : .off
        dxRBNDigitalCheckbox?.state = dx.useRBNDigital ? .on : .off
        dxAgePopup?.selectItem(withTag: dx.maxAgeMinutes)
        dxNodePopup?.selectItem(withTag: dx.nodeIndex)
        dxStatusLabel?.stringValue = dx.statusText
        dxStatusLabel?.toolTip = dx.statusText
        updateActivity()
    }

    /// The Activity tab, only while it shows (the spots change often).
    private func updateActivity() {
        guard let v = activityView, (infoTabView?.selectedTabViewItem?.identifier as? String) == "activity" else { return }
        let call = (radio.station?.callsign ?? "").trimmingCharacters(in: .whitespaces)
        let from = call.isEmpty ? nil : DXCC.shared.lookup(call)?.continent
        v.from = from
        v.minutes = dx.maxAgeMinutes
        v.activity = BandActivity(spots: dx.store.spots, from: from)
        v.notice = !dx.showSpots ? "Spots are off: turn them on in the DX Cluster tab"
            : dx.store.spots.isEmpty ? "No spots yet (see the DX Cluster tab)" : nil
    }

    @IBAction func dxShowChanged(_ sender: NSButton) {
        dx.showSpots = sender.state == .on
        syncDXCluster()
    }

    @IBAction func dxSourceChanged(_ sender: NSButton) {
        let on = sender.state == .on
        if sender === dxClusterCheckbox { dx.useCluster = on }
        if sender === dxRBNCWCheckbox { dx.useRBNCW = on }
        if sender === dxRBNDigitalCheckbox { dx.useRBNDigital = on }
        syncDXCluster()
    }

    @IBAction func dxAgeChosen(_ sender: NSPopUpButton) {
        if let m = sender.selectedItem?.tag, m > 0 { dx.maxAgeMinutes = m }
        syncDXCluster()
    }

    @IBAction func dxClear(_ sender: Any?) {
        dx.clearSpots()
    }

    @IBAction func dxNodeChosen(_ sender: NSPopUpButton) {
        switch sender.selectedItem?.tag ?? 0 {
        case -1: addNode()
        case -2:
            var list = dx.nodes
            guard list.count > 1, list.indices.contains(dx.nodeIndex) else { break }
            list.remove(at: dx.nodeIndex)
            dx.nodes = list
            dx.nodeIndex = 0
        case let i where i >= 0: dx.nodeIndex = i
        default: break
        }
        fillNodePopup()
        syncDXCluster()
    }

    /// A node of one's choice: "host:port" (port 23 if left out).
    private func addNode() {
        let alert = NSAlert()
        alert.messageText = "Add a DX Cluster node"
        alert.informativeText = "Address as host:port (port 23 if left out), e.g. dxc.ve7cc.net:23. The name is shown in the list."
        let name = NSTextField(frame: NSRect(x: 0, y: 30, width: 260, height: 22))
        name.placeholderString = "Name (e.g. the node's callsign)"
        let address = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
        address.placeholderString = "host:port"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 52))
        box.addSubview(name)
        box.addSubview(address)
        alert.accessoryView = box
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let n = name.stringValue.trimmingCharacters(in: .whitespaces)
        guard let node = DXClusterNode.parse(address.stringValue, name: n.isEmpty ? nil : n) else {
            NSSound.beep()
            return
        }
        var list = dx.nodes
        list.append(node)
        dx.nodes = list
        dx.nodeIndex = list.count - 1
    }

    private func render() {
        guard radio.state.isConnected, view.window != nil else {
            if showing { clear() }
            return
        }
        showing = true
        let audio = radio.audio.buffer.latestPlayed(analyzer.fftSize)
        let passband = AFPassband(radio.filterEdges)
        if let oscilloscopeView {
            oscilloscopeView.trace = analyzer.oscilloscope(audio, width: oscilloscopeView.plotWidth)
        }
        if let spectrumView {
            let values = analyzer.spectrum(audio, passband: passband, width: spectrumView.plotWidth)
            spectrumView.update(values: values, axisTop: analyzer.axisTop(for: passband))
        }
    }

    private func clear() {
        showing = false
        analyzer.reset()
        oscilloscopeView?.trace = []
        spectrumView?.clear()
    }

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        if state.isConnected { analyzer.reset() }
    }
}
