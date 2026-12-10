import UIKit
import ShackCore
import X6100Kit

/// What MainViewController asks of an app's panel beyond PHONE's.
@MainActor
protocol AppPanel: AnyObject {
    /// What the app shows in the scope's place (nil: the scope).
    var scopePanel: UIViewController? { get }
    /// The app is closing (another app, or disconnecting): give the radio back.
    func appWillClose()
    /// A view of the panel the scope is laid over (narrower than the screen:
    /// the panel then starts right under the radio panel). nil: the scope
    /// keeps the full width, above the panel.
    var scopeGuide: UIView? { get }
}

extension AppPanel {
    var scopeGuide: UIView? { nil }
}

/// App area of FT8/FT4/FT2, as the Mac's FTxContextViewController: the
/// views of ShackCore's FTxSession, which decodes, runs the QSO and
/// transmits. The scope's place is taken by the audio waterfall
/// (`scopePanel`); this panel has the mode, band, list and transmit
/// controls, the messages and the PSK Reporter map. The TX bar in the
/// footer (FTxTXBarViewController) starts and stops transmitting.
///
/// - Double-tap a message: answer its sender (the DX station: amber rows,
///   the green RX marker on its frequency) in the other slots.
/// - Auto: the QSO moves on by itself as the DX station answers, up to
///   RR73 / 73, then transmitting stops.
/// - Hold Freq.: transmit on the red TX marker; off, transmit on the DX
///   station's frequency (the marker moves there).
///
/// XIB: FTxContextViewController.xib (File's Owner: FTxContextViewController)
///   - modeControl: UISegmentedControl → modeChanged: (FT8 / FT4 / FT2)
///   - bandButton, showButton, txMessageButton: UIButton (menus filled in code)
///   - autoSwitch → autoChanged:, holdFreqSwitch → holdFreqChanged:, or
///     instead autoButton → toggleAuto:, holdFreqButton → toggleHoldFreq:,
///     Clear button → clearMessages: (the message list)
///   - messagesFrame, mapFrame: views (e.g. FrameView) the message list
///     and the map are built in, filling them
///   - mapButton → showMap: (the iPhone, Pocket, which has no map frame:
///     `onShowMap` shows the map in a sheet, through `showMap(in:)`)
/// All outlets are optional.
@MainActor
final class FTxContextViewController: UIViewController, AppPanel, RadioObserver {
    @IBOutlet private var modeControl: UISegmentedControl?
    @IBOutlet private var bandButton: UIButton?
    @IBOutlet private var showButton: UIButton?
    @IBOutlet private var txMessageButton: UIButton?
    @IBOutlet private var autoSwitch: UISwitch?
    @IBOutlet private var holdFreqSwitch: UISwitch?
    @IBOutlet private var messagesFrame: UIView?
    @IBOutlet private var mapFrame: UIView?
    @IBOutlet private var mapButton: UIButton?
    /// On/off buttons in place of the switches (the iPhone): filled when on.
    @IBOutlet private var autoButton: UIButton?
    @IBOutlet private var holdFreqButton: UIButton?

    /// The Map button (the iPhone): the screen shows the map its own way.
    var onShowMap: (() -> Void)?

    /// The messages shown, and when they change: the iPhone (Pocket) sends
    /// them to the Apple Watch.
    var messageLog: FTxMessageLog { list.log }
    var onMessagesChanged: (() -> Void)? {
        get { list.onReload }
        set { list.onReload = newValue }
    }

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// The app itself (decoding, QSO, transmitting).
    let ftx = FTxSession()
    private let waterfall = FTxWaterfallViewController()
    private let list = FTxMessageListView()
    private let map = PSKMap()
    private var mapKey = ""
    private var mapPlace = ""
    private var mapTimer: Timer?
    private var stateObserver: NSObjectProtocol?
    private var closed = false

    /// The messages, kept while another app is shown, until quitting.
    private static var savedList: FTxMessageLog.Saved?

    var scopePanel: UIViewController? { waterfall }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        fillModeControl()
        autoSwitch?.isOn = ftx.auto
        holdFreqSwitch?.isOn = ftx.holdFreq
        updateToggleButtons()
        list.log.showAll = ftx.showAll
        updateShowButton()

        _ = waterfall.view
        let wf = waterfall.waterfallView
        wf.ftxProtocol = ftx.ftxProtocol
        wf.txHz = ftx.txHz
        wf.onTXChange = { [weak self] hz in self?.ftx.setTXHz(hz) }

        if let frame = messagesFrame {
            list.frame = frame.bounds.insetBy(dx: 4, dy: 4)
            list.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            list.layer.cornerRadius = 4
            frame.addSubview(list)
        }
        list.onAnswer = { [weak self] m, d, slotStart in self?.ftx.answer(m, decode: d, slotStart: slotStart) }
        list.log.dxCall = model.dxCall
        if let saved = Self.savedList { list.log.restore(saved) }
        if let frame = mapFrame { map.install(in: frame) }

        ftx.onRows = { [weak self] rows in self?.show(rows) }
        ftx.onResult = { [weak self] result, band in self?.list.log.add(result, band: band) }
        ftx.onTransmission = { [weak self] text, slotStart, hz in
            self?.list.log.addTX(text: text, slotStart: slotStart, frequency: hz)
        }
        ftx.onTXFrequency = { [weak self] hz in self?.waterfall.waterfallView.txHz = hz }
        ftx.onRXFrequency = { [weak self] hz in self?.waterfall.waterfallView.rxHz = hz }
        ftx.onBand = { [weak self] in self?.updateBandButton() }
        ftx.onStation = { [weak self] in self?.updateStation() }
        ftx.onSpots = { [weak self] in self?.refreshMap() }
        ftx.onPSKState = { [weak self] state in self?.map.connectionState = state }
        stateObserver = NotificationCenter.default.addObserver(forName: FTxSession.stateChanged, object: ftx, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateTXMessageButton()
                self?.updateToggleButtons()
            }
        }
        let mapTimer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMap() }
        }
        RunLoop.main.add(mapTimer, forMode: .common)
        self.mapTimer = mapTimer
        radio.addObserver(self)

        ftx.start()
        updateBandButton()
        updateTXMessageButton()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        map.layOutLabels()
    }

    // MARK: Map elsewhere (the iPhone)

    @IBAction func showMap(_ sender: Any) { onShowMap?() }

    /// Builds the map in `container` (the iPhone's Map sheet), with the
    /// stations heard so far.
    func showMap(in container: UIView) {
        map.install(in: container)
        mapKey = ""
        mapPlace = ""
        refreshMap()
    }

    /// The map's labels, when the sheet lays out.
    func layOutMap() { map.layOutLabels() }

    func appWillClose() {
        guard !closed else { return }
        closed = true
        Self.savedList = list.log.saved
        mapTimer?.invalidate()
        mapTimer = nil
        if let stateObserver { NotificationCenter.default.removeObserver(stateObserver) }
        stateObserver = nil
        radio.removeObserver(self)
        ftx.stop()
    }

    private func show(_ rows: [AudioWaterfall.Row]) {
        guard !closed else { return }
        let wf = waterfall.waterfallView
        wf.add(rows)
        ftx.columns = wf.plotColumns
        onWaterfallRows?(rows)
    }

    // MARK: For the Apple Watch (on the iPhone)

    /// The waterfall's new rows, as they come (the iPhone sends them on).
    var onWaterfallRows: (([AudioWaterfall.Row]) -> Void)?

    /// The TX marker moved elsewhere (the Watch): as dragged here.
    func setTXHz(_ hz: Int) {
        let hz = FTx.clampTX(hz, for: ftx.ftxProtocol)
        ftx.setTXHz(hz)
        waterfall.waterfallView.txHz = hz
    }

    /// Hold freq. set elsewhere (the Watch).
    func setHoldFreq(_ on: Bool) {
        ftx.holdFreq = on
        updateToggleButtons()
    }

    // MARK: Mode, band, list

    private func fillModeControl() {
        guard let c = modeControl else { return }
        c.removeAllSegments()
        for (i, proto) in FTxProtocol.allCases.enumerated() {
            c.insertSegment(withTitle: proto.name, at: i, animated: false)
        }
        c.selectedSegmentIndex = FTxProtocol.allCases.firstIndex(of: ftx.ftxProtocol) ?? 0
    }

    @IBAction func modeChanged(_ sender: UISegmentedControl) {
        let all = Array(FTxProtocol.allCases)
        guard all.indices.contains(sender.selectedSegmentIndex) else { return }
        selectProtocol(all[sender.selectedSegmentIndex])
    }

    /// FT8 / FT4 / FT2, from the mode control or elsewhere (the Apple
    /// Watch, on the iPhone).
    func selectProtocol(_ p: FTxProtocol) {
        guard p != ftx.ftxProtocol else { return }
        modeControl?.selectedSegmentIndex = FTxProtocol.allCases.firstIndex(of: p) ?? 0
        waterfall.waterfallView.ftxProtocol = p
        ftx.setProtocol(p)
        waterfall.waterfallView.txHz = ftx.txHz
        updateBandButton()
    }

    private static func khzText(_ hz: Int) -> String {
        let khz = Double(hz) / 1000
        return khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz)) kHz" : "\(khz) kHz"
    }

    /// The band menu, with the band the radio is on (if any) ticked.
    private func updateBandButton() {
        refreshMap()
        guard let b = bandButton else { return }
        let current = ftx.currentBand
        b.menu = UIMenu(children: ftx.bands.map { band in
            UIAction(title: "\(band.name)  \(Self.khzText(band.dialHz))",
                     state: band.dialHz == current?.dialHz ? .on : .off) { [weak self] _ in
                self?.ftx.choose(band: band)
            }
        })
        b.showsMenuAsPrimaryAction = true
        setTitle(b, "Band: " + (current?.name ?? "—"))
    }

    private func updateShowButton() {
        guard let b = showButton else { return }
        let all = list.log.showAll
        b.menu = UIMenu(children: [
            UIAction(title: "All", state: all ? .on : .off) { [weak self] _ in self?.setShowAll(true) },
            UIAction(title: "CQ and mine", state: all ? .off : .on) { [weak self] _ in self?.setShowAll(false) },
        ])
        b.showsMenuAsPrimaryAction = true
        setTitle(b, "Show: " + (all ? "All" : "CQ and mine"))
    }

    private func setShowAll(_ all: Bool) {
        list.log.showAll = all
        ftx.showAll = all
        updateShowButton()
    }

    /// A menu button's title, keeping the XIB's style.
    private func setTitle(_ b: UIButton, _ title: String) {
        b.setStyledTitle(title)
    }

    private func updateStation() {
        list.log.ownCall = radio.station?.callsign ?? ""
        list.log.ownGrid = radio.station?.locator ?? ""
        list.log.dxCall = model.dxCall
        updateTXMessageButton()
    }

    // MARK: PSK Reporter map

    /// The map again, if what it shows has changed.
    private func refreshMap() {
        guard map.mapView.superview != nil else { return }
        let shown = ftx.spots
        let locator = radio.station?.locator ?? ""
        let place = "\(ftx.currentBand?.name ?? "-") \(ftx.ftxProtocol.name) \(locator)"
        let key = place + " " + shown.map { String($0.sequence) }.joined(separator: ",")
        guard key != mapKey else { return }
        // Another band, mode or locator: fitted to its stations again.
        if place != mapPlace {
            mapPlace = place
            map.resetView()
        }
        mapKey = key
        map.show(shown, from: locator)
    }

    // MARK: Transmit controls

    @IBAction func autoChanged(_ sender: UISwitch) {
        ftx.auto = sender.isOn
    }

    @IBAction func holdFreqChanged(_ sender: UISwitch) {
        ftx.holdFreq = sender.isOn
    }

    @IBAction func toggleAuto(_ sender: Any) {
        ftx.auto.toggle()
        updateToggleButtons()
    }

    @IBAction func toggleHoldFreq(_ sender: Any) {
        ftx.holdFreq.toggle()
        updateToggleButtons()
    }

    /// Auto and Hold as on/off buttons: filled when on, grey when off.
    private func updateToggleButtons() {
        for (button, title, on) in [(autoButton, "Auto", ftx.auto), (holdFreqButton, "Hold", ftx.holdFreq)] {
            guard let button else { continue }
            var c: UIButton.Configuration = on ? .filled() : .gray()
            c.title = title
            c.titleLineBreakMode = .byClipping
            button.configuration = c
        }
    }

    /// Clear (right of Hold Freq.): the message list emptied.
    @IBAction func clearMessages(_ sender: Any) {
        list.log.clear()
    }

    /// Tx1…Tx6: the current one ticked, the empty ones disabled.
    private func updateTXMessageButton() {
        list.log.dxCall = model.dxCall
        guard let b = txMessageButton else { return }
        b.menu = UIMenu(children: FTxQSO.Step.allCases.map { s in
            let text = ftx.qso.text(of: s)
            return UIAction(title: "Tx\(s.rawValue)  " + (text.isEmpty ? "—" : text),
                            attributes: text.isEmpty ? .disabled : [],
                            state: ftx.qso.step == s ? .on : .off) { [weak self] _ in
                self?.ftx.choose(step: s)
            }
        })
        b.showsMenuAsPrimaryAction = true
        if let s = ftx.qso.step {
            setTitle(b, "Tx\(s.rawValue)  \(ftx.qso.text(of: s))")
        } else {
            setTitle(b, "Tx: —")
        }
    }

    // MARK: For the TX bar

    func callCQ() { ftx.callCQ() }
    func setTXEnabled(_ on: Bool) { ftx.setTXEnabled(on) }
    func halt() { ftx.halt() }
    var txEnabled: Bool { ftx.txEnabled }
    var statusText: String { ftx.statusText }
    var isTransmittingNow: Bool { ftx.transmitting }
    var canEnableTX: Bool { ftx.canEnableTX }

    // MARK: RadioObserver

    func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected { waterfall.waterfallView.clear() }
    }
}

/// The audio waterfall in the scope's place, in a rounded frame.
@MainActor
final class FTxWaterfallViewController: UIViewController {
    let waterfallView = FTxWaterfallView()

    override func loadView() {
        // A real size first: insetting a zero rect gives a null rect, and
        // autoresizing never recovers from it (the waterfall stayed black).
        let frame = FrameView(frame: CGRect(x: 0, y: 0, width: 800, height: 170))
        frame.cornerRadius = 12
        frame.backgroundColor = .black
        waterfallView.frame = frame.bounds.insetBy(dx: 4, dy: 4)
        waterfallView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        waterfallView.layer.cornerRadius = 8
        frame.addSubview(waterfallView)
        view = frame
    }
}
