import AppKit
import UniformTypeIdentifiers
import ShackCore
import X6100Kit

/// Context panel of the FT8/FT4/FT2 app: the views of ShackCore's
/// FTxSession, which decodes, runs the QSO and transmits (shared with the
/// iPad). The scope's place is taken by the audio waterfall
/// (FTxWaterfallViewController, `scopePanel`); this panel has the mode,
/// band, list and transmit controls, the messages and the PSK Reporter
/// map. The TX bar in the footer (FTxTXBarViewController) starts and stops
/// transmitting.
///
/// - Double-click a message: answer its sender (the DX station: amber rows,
///   the green RX marker on its frequency) in the other slots.
/// - Auto: the QSO moves on by itself as the DX station answers, up to
///   RR73 / 73, then transmitting stops.
/// - Hold Freq.: transmit on the red TX marker; off, transmit on the DX
///   station's frequency (the marker moves there).
///
/// While it is open the radio is in USB-D with DSP off and a 100–3100 Hz
/// filter, on the dial frequency of the chosen band; the radio bar locks
/// everything but PRE, ATT, RF gain and the volume.
///
/// XIB: FTxContextViewController.xib
///   - modePopup:      NSPopUpButton → modeChanged(_:)  (FT8 / FT4 / FT2)
///   - bandPopup:      NSPopUpButton → bandChanged(_:)  (the bands of the mode)
///   - showPopup:      NSPopUpButton → showChanged(_:)  (All / CQ and mine)
///   - txMessagePopup: NSPopUpButton → txMessageChosen(_:) (Tx1…Tx6, the
///                     current one selected)
///   - autoCheckbox:   NSButton (Check) → autoChanged(_:)
///   - holdFreqCheckbox: NSButton (Check) → holdFreqChanged(_:)
///   - Clear: NSButton → clearMessages(_:) (empties the message list)
///   - Log: NSButton → openLog(_:) (the FT8 log, ADIFLog.ft8URL, in the
///     default text editor; QSOs are logged when RR73 or 73 goes out)
///   - messagesFrame:  NSView (e.g. a FrameView) where the message list is
///                     built in code, filling it
///   - mapFrame:       NSView (e.g. a FrameView) where the PSK Reporter map
///                     is built in code, filling it
/// Popup items are filled in code; all outlets are optional.
final class FTxContextViewController: PanelViewController {
    @IBOutlet weak var modePopup: NSPopUpButton?
    @IBOutlet weak var bandPopup: NSPopUpButton?
    @IBOutlet weak var showPopup: NSPopUpButton?
    @IBOutlet weak var txMessagePopup: NSPopUpButton?
    @IBOutlet weak var autoCheckbox: NSButton?
    @IBOutlet weak var holdFreqCheckbox: NSButton?
    @IBOutlet weak var messagesFrame: NSView?
    @IBOutlet weak var mapFrame: NSView?

    /// Posted when the transmit state changes (for the TX bar); userInfo
    /// "info": a message to show.
    static let transmitStateChanged = FTxSession.stateChanged

    /// The app itself (decoding, QSO, transmitting).
    let ftx = FTxSession()
    private let waterfall = FTxWaterfallViewController()
    private let list = FTxMessageList()
    private let map = PSKMap()
    private var mapKey = ""
    private var mapTimer: Timer?
    private var stateObserver: NSObjectProtocol?
    private var closed = false

    /// The messages, kept while another app is shown, until quitting.
    private static var savedList: FTxMessageList.Saved?

    override var scopePanel: PanelViewController? { waterfall }

    override func viewDidLoad() {
        super.viewDidLoad()
        fillModePopup()
        fillBandPopup()
        if let p = showPopup {
            p.removeAllItems()
            p.addItem(withTitle: "Show: All")
            p.addItem(withTitle: "Show: CQ and mine")
            p.selectItem(at: ftx.showAll ? 0 : 1)
        }
        list.showAll = ftx.showAll
        autoCheckbox?.state = ftx.auto ? .on : .off
        autoCheckbox?.toolTip = "Answer by itself as the QSO goes on, up to RR73 / 73"
        holdFreqCheckbox?.state = ftx.holdFreq ? .on : .off
        holdFreqCheckbox?.toolTip = "On: transmit on the red marker. Off: on the frequency of the station you answer"

        _ = waterfall.view
        if let wf = waterfall.waterfallView {
            wf.ftxProtocol = ftx.ftxProtocol
            wf.txHz = ftx.txHz
            wf.onTXChange = { [weak self] hz in self?.ftx.setTXHz(hz) }
            ftx.columns = wf.plotColumns
        }

        if let frame = messagesFrame { list.install(in: frame) }
        list.onDoubleClick = { [weak self] m, d, slotStart in self?.ftx.answer(m, decode: d, slotStart: slotStart) }
        list.dxCall = model.dxCall
        if let saved = Self.savedList { list.restore(saved) }
        if let frame = mapFrame { map.install(in: frame) }

        ftx.onRows = { [weak self] rows in self?.show(rows) }
        ftx.onResult = { [weak self] result, band in self?.list.add(result, band: band) }
        ftx.onTransmission = { [weak self] text, slotStart, hz in self?.list.addTX(text: text, slotStart: slotStart, frequency: hz) }
        ftx.onTXFrequency = { [weak self] hz in self?.waterfall.waterfallView?.txHz = hz }
        ftx.onRXFrequency = { [weak self] hz in self?.waterfall.waterfallView?.rxHz = hz }
        ftx.onBand = { [weak self] in self?.updateBandSelection() }
        ftx.onStation = { [weak self] in self?.updateStation() }
        ftx.onSpots = { [weak self] in self?.refreshMap() }
        ftx.onPSKState = { [weak self] state in self?.map.connectionState = state }
        stateObserver = NotificationCenter.default.addObserver(forName: FTxSession.stateChanged, object: ftx, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTXMessagePopup() }
        }
        let mapTimer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMap() }
        }
        RunLoop.main.add(mapTimer, forMode: .common)
        self.mapTimer = mapTimer

        ftx.start()
        updateTXMessagePopup()
    }

    override func panelWillClose() {
        guard !closed else { return }
        closed = true
        Self.savedList = list.saved
        mapTimer?.invalidate()
        mapTimer = nil
        if let stateObserver { NotificationCenter.default.removeObserver(stateObserver) }
        ftx.stop()
    }

    /// Log: the ADIF log in the default text editor (TextEdit unless set
    /// otherwise), made with its header if there is no QSO yet.
    @IBAction func openLog(_ sender: Any?) {
        let url = ADIFLog.ensure()
        let ws = NSWorkspace.shared
        if let editor = ws.urlForApplication(toOpen: UTType.plainText) {
            ws.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            ws.open(url)
        }
    }

    /// Clear: the message list is emptied (the QSO in course goes on).
    @IBAction func clearMessages(_ sender: Any?) {
        list.clear()
    }

    private func show(_ rows: [AudioWaterfall.Row]) {
        guard !closed, let wf = waterfall.waterfallView else { return }
        wf.add(rows)
        ftx.columns = wf.plotColumns
    }

    // MARK: Mode, band, list

    private func fillModePopup() {
        guard let p = modePopup else { return }
        p.removeAllItems()
        for proto in FTxProtocol.allCases {
            p.addItem(withTitle: proto.name)
            p.lastItem?.tag = proto.rawValue
        }
        p.selectItem(withTag: ftx.ftxProtocol.rawValue)
    }

    private func fillBandPopup() {
        guard let p = bandPopup else { return }
        p.removeAllItems()
        for (i, band) in ftx.bands.enumerated() {
            p.addItem(withTitle: "\(band.name)  \(Self.khzText(band.dialHz))")
            p.lastItem?.tag = i
        }
        updateBandSelection()
    }

    private static func khzText(_ hz: Int) -> String {
        let khz = Double(hz) / 1000
        return khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz)) kHz" : "\(khz) kHz"
    }

    /// The band whose dial frequency the radio is on, if any.
    private func updateBandSelection() {
        refreshMap()
        guard let p = bandPopup else { return }
        if let f = radio.frequency, let i = ftx.bands.firstIndex(where: { $0.dialHz == f }) {
            p.selectItem(withTag: i)
        } else {
            p.select(nil)
        }
    }

    @IBAction func modeChanged(_ sender: NSPopUpButton) {
        guard let p = FTxProtocol(rawValue: sender.selectedTag()), p != ftx.ftxProtocol else { return }
        waterfall.waterfallView?.ftxProtocol = p
        ftx.setProtocol(p)
        fillBandPopup()
        waterfall.waterfallView?.txHz = ftx.txHz
    }

    @IBAction func bandChanged(_ sender: NSPopUpButton) {
        let bands = ftx.bands
        let i = sender.selectedTag()
        guard bands.indices.contains(i) else { return }
        ftx.choose(band: bands[i])
    }

    @IBAction func showChanged(_ sender: NSPopUpButton) {
        list.showAll = sender.indexOfSelectedItem == 0
        ftx.showAll = list.showAll
    }

    private func updateStation() {
        list.ownCall = radio.station?.callsign ?? ""
        list.ownGrid = radio.station?.locator ?? ""
        list.dxCall = model.dxCall
        updateTXMessagePopup()
    }

    // MARK: PSK Reporter map

    /// The map again, if what it shows has changed.
    private func refreshMap() {
        guard map.mapView.superview != nil else { return }
        let shown = ftx.spots
        let locator = radio.station?.locator ?? ""
        let key = "\(ftx.currentBand?.name ?? "-") \(ftx.ftxProtocol.name) \(locator) "
            + shown.map { String($0.sequence) }.joined(separator: ",")
        guard key != mapKey else { return }
        mapKey = key
        map.show(shown, from: locator)
    }

    // MARK: Transmit controls

    @IBAction func autoChanged(_ sender: NSButton) {
        ftx.auto = sender.state == .on
    }

    @IBAction func holdFreqChanged(_ sender: NSButton) {
        ftx.holdFreq = sender.state == .on
    }

    @IBAction func txMessageChosen(_ sender: NSPopUpButton) {
        guard let s = FTxQSO.Step(rawValue: sender.selectedTag()), !ftx.qso.text(of: s).isEmpty else {
            updateTXMessagePopup()
            return
        }
        ftx.choose(step: s)
    }

    private func updateTXMessagePopup() {
        guard let p = txMessagePopup else { return }
        p.autoenablesItems = false
        p.removeAllItems()
        for s in FTxQSO.Step.allCases {
            let text = ftx.qso.text(of: s)
            p.addItem(withTitle: "Tx\(s.rawValue)  " + (text.isEmpty ? "—" : text))
            p.lastItem?.tag = s.rawValue
            p.lastItem?.isEnabled = !text.isEmpty
        }
        if let s = ftx.qso.step { p.selectItem(withTag: s.rawValue) } else { p.select(nil) }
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

    override func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected { waterfall.waterfallView?.clear() }
    }
}
