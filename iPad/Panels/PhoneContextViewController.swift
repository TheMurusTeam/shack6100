import UIKit
import ShackCore
import X6100Kit

/// The strip under the scope in PHONE, as the Mac's VoiceContextViewController:
/// the info tabs on the left, in a rounded frame, and the AF scopes of the
/// audio being heard on the right, oscilloscope over AF spectrum.
///
/// Info tabs (a segmented control; the last one chosen comes back): the DX
/// Cluster options (spots on the waterfall, DXClusterModel), the activity
/// per band and continent, the band conditions, the MUF map (KC2G), the
/// ionospheric foF2 map (BoM) and the space weather (NOAA SWPC).
///
/// XIB: PhoneContextViewController.xib (File's Owner: PhoneContextViewController)
///   - oscilloscopeView: View, class AFOscilloscopeView
///   - spectrumView:     View, class AFSpectrumView
///   - tabsControl:      UISegmentedControl (segments set in code) → tabChosen:
///   - dxPanel:          View with the DX Cluster options:
///       dxShowSwitch → dxShowChanged:; dxClusterSwitch, dxRBNCWSwitch,
///       dxRBNDigitalSwitch → dxSourceChanged:; dxNodeButton, dxAgeButton
///       (menus set in code); Clear → dxClear:; dxStatusLabel
///   - activityView:     View, class BandActivityView
///   - bandConditionsView: View, class BandConditionsView
///   - mufView: MUFMapView, ionosphereView: IonosphereMapView,
///     spaceWeatherView: SpaceWeatherView
/// The tab views share the same place; one shows at a time.
/// All outlets are optional: the iPhone's BANDS (Pocket, PocketBands.xib)
/// has no tab control and no AF scopes; there every area shows, one under
/// the other, and the activity is kept up to date.
@MainActor
final class PhoneContextViewController: UIViewController, RadioObserver {
    @IBOutlet private var oscilloscopeView: AFOscilloscopeView?
    @IBOutlet private var spectrumView: AFSpectrumView?
    @IBOutlet private var tabsControl: UISegmentedControl?
    @IBOutlet private var dxPanel: UIView?
    @IBOutlet private var dxShowSwitch: UISwitch?
    @IBOutlet private var dxClusterSwitch: UISwitch?
    @IBOutlet private var dxRBNCWSwitch: UISwitch?
    @IBOutlet private var dxRBNDigitalSwitch: UISwitch?
    @IBOutlet private var dxNodeButton: UIButton?
    @IBOutlet private var dxAgeButton: UIButton?
    @IBOutlet private var dxStatusLabel: UILabel?
    @IBOutlet private var activityView: BandActivityView?
    @IBOutlet private var bandConditionsView: BandConditionsView?
    @IBOutlet private var mufView: MUFMapView?
    @IBOutlet private var ionosphereView: IonosphereMapView?
    @IBOutlet private var spaceWeatherView: SpaceWeatherView?

    private var radio: Radio { AppModel.shared.radio }
    private let analyzer = AFAnalyzer()
    /// The radio renders its AF scopes every 50 ms; the scale follows the
    /// signal at the same speed only at the same rate.
    private static let frameInterval = 0.05
    private var timer: Timer?
    private var showing = false
    private var observers: [NSObjectProtocol] = []
    private var conditionsTimer: Timer?
    private var dx: DXClusterModel { DXClusterModel.shared }

    /// The tabs, in order: identifier (saved, as on the Mac), title, view.
    /// Those the XIB has (all of them on the iPad).
    private lazy var tabs: [(id: String, title: String, view: UIView)] = {
        let all: [(String, String, UIView?)] = [
            ("dx", "DX Cluster", dxPanel),
            ("activity", "Activity", activityView),
            ("bands", "Bands", bandConditionsView),
            ("muf", "MUF", mufView),
            ("iono", "Ionosphere", ionosphereView),
            ("spacewx", "Space Wx", spaceWeatherView),
        ]
        return all.compactMap { t in t.2.map { (id: t.0, title: t.1, view: $0) } }
    }()
    private static let tabKey = "PhoneInfoTab"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        radio.addObserver(self)
        clear()
        setUpTabs()
        setUpDXCluster()
        setUpBandConditions()
        // Coming from another app: the mode and filter of the band (USB/LSB
        // 100–3000 on an amateur or CB band, AM 0–5000 elsewhere); then the
        // user's. Not at connection. As the Mac's VoiceContextViewController.
        AppModel.shared.session.enterPhone()
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    private func observe(_ name: Notification.Name, _ body: @escaping @MainActor (PhoneContextViewController) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        })
    }

    // MARK: Info tabs

    private func setUpTabs() {
        // No tab control (the iPhone's BANDS, PocketBands.xib): all the
        // areas show, one under the other.
        guard let tabsControl else {
            for t in tabs { t.view.isHidden = false }
            return
        }
        tabsControl.removeAllSegments()
        for (i, t) in tabs.enumerated() { tabsControl.insertSegment(withTitle: t.title, at: i, animated: false) }
        let saved = UserDefaults.standard.string(forKey: Self.tabKey) ?? "bands"
        showTab(tabs.firstIndex { $0.id == saved } ?? tabs.count - 1)
    }

    @IBAction func tabChosen(_ sender: UISegmentedControl) {
        showTab(sender.selectedSegmentIndex)
        if tabs.indices.contains(sender.selectedSegmentIndex) {
            UserDefaults.standard.set(tabs[sender.selectedSegmentIndex].id, forKey: Self.tabKey)
        }
    }

    private func showTab(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        for (j, t) in tabs.enumerated() { t.view.isHidden = j != i }
        tabsControl?.selectedSegmentIndex = i
        updateActivity()
    }

    private var shownTab: String? {
        guard let c = tabsControl else { return nil }
        return tabs.indices.contains(c.selectedSegmentIndex) ? tabs[c.selectedSegmentIndex].id : nil
    }

    // MARK: DX Cluster

    private func setUpDXCluster() {
        dx.start()
        dxStatusLabel?.numberOfLines = 4
        dxStatusLabel?.font = .systemFont(ofSize: 12)
        observe(DXClusterModel.stateChanged) { $0.syncDXCluster() }
        observe(DXClusterModel.spotsChanged) { $0.syncDXCluster() }
        syncDXCluster()
    }

    private func syncDXCluster() {
        dxShowSwitch?.isOn = dx.showSpots
        dxClusterSwitch?.isOn = dx.useCluster
        dxRBNCWSwitch?.isOn = dx.useRBNCW
        dxRBNDigitalSwitch?.isOn = dx.useRBNDigital
        dxStatusLabel?.text = dx.statusText
        makeMenus()
        updateActivity()
    }

    /// The node menu (the nodes, Add Node…, Remove This Node) and the
    /// spots' age menu, as the Mac's pop-ups.
    private func makeMenus() {
        let current = dx.nodes.indices.contains(dx.nodeIndex) ? dx.nodes[dx.nodeIndex] : nil
        var items: [UIMenuElement] = dx.nodes.enumerated().map { i, n in
            UIAction(title: n.name, subtitle: n.address, state: i == dx.nodeIndex ? .on : .off) { [weak self] _ in
                self?.dx.nodeIndex = i
                self?.syncDXCluster()
            }
        }
        var edit: [UIMenuElement] = [UIAction(title: "Add Node…", image: UIImage(systemName: "plus")) { [weak self] _ in
            self?.addNode()
        }]
        if dx.nodes.count > 1 {
            edit.append(UIAction(title: "Remove This Node", image: UIImage(systemName: "minus"), attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                var list = self.dx.nodes
                guard list.count > 1, list.indices.contains(self.dx.nodeIndex) else { return }
                list.remove(at: self.dx.nodeIndex)
                self.dx.nodes = list
                self.dx.nodeIndex = 0
                self.syncDXCluster()
            })
        }
        items.append(UIMenu(options: .displayInline, children: edit))
        dxNodeButton?.menu = UIMenu(children: items)
        dxNodeButton?.showsMenuAsPrimaryAction = true
        dxNodeButton?.setTitle(current.map { "Node: \($0.name)" } ?? "Node", for: .normal)

        dxAgeButton?.menu = UIMenu(children: DXClusterModel.ages.map { m in
            UIAction(title: "Last \(m) min", state: m == dx.maxAgeMinutes ? .on : .off) { [weak self] _ in
                self?.dx.maxAgeMinutes = m
                self?.syncDXCluster()
            }
        })
        dxAgeButton?.showsMenuAsPrimaryAction = true
        dxAgeButton?.setTitle("Last \(dx.maxAgeMinutes) min", for: .normal)
    }

    @IBAction func dxShowChanged(_ sender: UISwitch) {
        dx.showSpots = sender.isOn
        syncDXCluster()
    }

    @IBAction func dxSourceChanged(_ sender: UISwitch) {
        if sender === dxClusterSwitch { dx.useCluster = sender.isOn }
        if sender === dxRBNCWSwitch { dx.useRBNCW = sender.isOn }
        if sender === dxRBNDigitalSwitch { dx.useRBNDigital = sender.isOn }
        syncDXCluster()
    }

    @IBAction func dxClear(_ sender: Any) {
        dx.clearSpots()
    }

    /// A node of one's choice: "host:port" (port 23 if left out).
    private func addNode() {
        let alert = UIAlertController(title: "Add a DX Cluster node",
                                      message: "Address as host:port (port 23 if left out), e.g. dxc.ve7cc.net:23. The name is shown in the list.",
                                      preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "Name (e.g. the node's callsign)" }
        alert.addTextField {
            $0.placeholder = "host:port"
            $0.keyboardType = .URL
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Add", style: .default) { [weak self, weak alert] _ in
            guard let self, let fields = alert?.textFields, fields.count == 2 else { return }
            let name = (fields[0].text ?? "").trimmingCharacters(in: .whitespaces)
            guard let node = DXClusterNode.parse(fields[1].text ?? "", name: name.isEmpty ? nil : name) else { return }
            var list = self.dx.nodes
            list.append(node)
            self.dx.nodes = list
            self.dx.nodeIndex = list.count - 1
            self.syncDXCluster()
        })
        present(alert, animated: true)
    }

    /// The Activity tab, only while it shows (the spots change often).
    private func updateActivity() {
        guard tabsControl == nil || shownTab == "activity", let activityView else { return }
        let call = (radio.station?.callsign ?? "").trimmingCharacters(in: .whitespaces)
        let from = call.isEmpty ? nil : DXCC.shared.lookup(call)?.continent
        activityView.from = from
        activityView.minutes = dx.maxAgeMinutes
        activityView.activity = BandActivity(spots: dx.store.spots, from: from)
        activityView.notice = !dx.showSpots ? "Spots are off: turn them on in the DX Cluster tab"
            : dx.store.spots.isEmpty ? "No spots yet (see the DX Cluster tab)" : nil
    }

    // MARK: Band conditions

    private func setUpBandConditions() {
        SolarConditionsModel.shared.start()
        IonosondeModel.shared.start()
        IonosphereMapModel.shared.start()
        SpaceWeatherModel.shared.start()
        for name in [SolarConditionsModel.changed, IonosondeModel.changed, IonosphereMapModel.changed,
                     SpaceWeatherModel.changed] {
            observe(name) { $0.updateBandConditions() }
        }
        // Day/night, the next change and the night shading move on by themselves.
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.bandConditionsView?.setNeedsDisplay()
                self?.mufView?.setNeedsDisplay()
                self?.ionosphereView?.setNeedsDisplay()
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
        let locator = radio.station?.locator ?? ""
        bandConditionsView?.locator = locator
        let iono = IonosondeModel.shared
        mufView?.stations = iono.stations
        mufView?.error = iono.error
        mufView?.locator = locator
        let im = IonosphereMapModel.shared
        ionosphereView?.map = im.map
        ionosphereView?.made = im.made
        ionosphereView?.error = im.error
        ionosphereView?.locator = locator
        let sw = SpaceWeatherModel.shared
        spaceWeatherView?.kp = sw.kp
        spaceWeatherView?.xray = sw.xray
        spaceWeatherView?.scales = sw.scales
        spaceWeatherView?.flux = sw.flux
        spaceWeatherView?.windSpeed = sw.windSpeed
        spaceWeatherView?.bz = sw.bz
        spaceWeatherView?.absorption = sw.absorption
        spaceWeatherView?.locator = locator
        spaceWeatherView?.error = sw.hasData ? nil : sw.error
    }

    func radioDidUpdateStation(_ radio: Radio) {
        updateBandConditions()
        updateActivity()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        timer?.invalidate()
        let t = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.render() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    /// No drawing in the background: nobody sees it.
    private func render() {
        guard let oscilloscopeView, let spectrumView else { return }      // none on the iPhone
        guard radio.state.isConnected, view.window != nil,
              UIApplication.shared.applicationState != .background else {
            if showing { clear() }
            return
        }
        showing = true
        let audio = radio.audio.buffer.latestPlayed(analyzer.fftSize)
        let passband = AFPassband(radio.filterEdges)
        oscilloscopeView.trace = analyzer.oscilloscope(audio, width: oscilloscopeView.plotWidth)
        let values = analyzer.spectrum(audio, passband: passband, width: spectrumView.plotWidth)
        spectrumView.update(values: values, axisTop: analyzer.axisTop(for: passband))
    }

    private func clear() {
        showing = false
        analyzer.reset()
        oscilloscopeView?.trace = []
        spectrumView?.clear()
    }

    func radio(_ radio: Radio, didChangeState state: TransportState) {
        if state.isConnected { analyzer.reset() }
    }
}
