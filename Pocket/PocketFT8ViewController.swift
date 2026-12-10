import UIKit
import ShackCore
import X6100Kit

/// FT8 / FT4 / FT2 on the iPhone, top to bottom:
///   - a very compact radio strip: the iPad's RadioPanelViewController with
///     PocketRadioStrip.xib (S-meter, frequency, mute, ATU, Levels);
///   - the FT8 audio waterfall (the FTx panel's `scopePanel`);
///   - the FTx panel: the iPad's FTxContextViewController with
///     PocketFTxPanel.xib (mode, band, show, Tx message, the messages,
///     Auto, Hold, Clear, Map; the PSK Reporter map in a sheet);
///   - the TX bar: the iPad's FTxTXBarViewController with PocketFTxTXBar.xib.
@MainActor
final class PocketFT8ViewController: UIViewController, PocketAppBody {
    private let strip = RadioPanelViewController(nibName: "PocketRadioStrip", bundle: nil)
    private let panel = FTxContextViewController(nibName: "PocketFTxPanel", bundle: nil)
    private lazy var txBar = FTxTXBarViewController(panel: panel, nibName: "PocketFTxTXBar")

    private static let stripHeight: CGFloat = 50
    private static let waterfallHeight: CGFloat = 110
    private static let txBarHeight: CGFloat = 120

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let stripContainer = PocketLayout.container(height: Self.stripHeight)
        let waterfallContainer = PocketLayout.container(height: Self.waterfallHeight)
        let panelContainer = PocketLayout.container(height: nil)
        let txBarContainer = PocketLayout.container(height: Self.txBarHeight)
        PocketLayout.column([stripContainer, waterfallContainer, panelContainer, txBarContainer], in: view)

        strip.app = .ft8        // before its view loads: no PHONE controls, no scan
        PocketLayout.embed(strip, in: stripContainer, parent: self)
        // The panel first: it starts the app and makes the waterfall.
        PocketLayout.embed(panel, in: panelContainer, parent: self)
        if let waterfall = panel.scopePanel { PocketLayout.embed(waterfall, in: waterfallContainer, parent: self) }
        PocketLayout.embed(txBar, in: txBarContainer, parent: self)

        strip.onShowLevels = { [weak self] button in
            guard let self else { return }
            PocketLevelsViewController.present(from: button, in: self)
        }
        // The Apple Watch: the messages each time they change, the
        // transmitter's state, and its commands.
        panel.onMessagesChanged = { [weak self] in self?.sendToWatch() }
        PocketWatchLink.shared.onCommand = { [weak self] command in self?.perform(command) }
        stateObserver = NotificationCenter.default.addObserver(forName: FTxSession.stateChanged, object: panel.ftx,
                                                               queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.ftxStateChanged(info: note.userInfo?["info"] as? String) }
        }
        wasEnabled = panel.ftx.txEnabled
        sendToWatch()
        panel.onShowMap = { [weak self] in
            guard let self else { return }
            PocketMapViewController.present(panel: self.panel, in: self)
        }
    }

    /// Leaving FT8 (another app, or disconnecting): the panel gives the
    /// radio back, as on the iPad.
    func appWillClose() {
        panel.onMessagesChanged = nil
        PocketWatchLink.shared.onCommand = nil
        streamWaterfall(false)
        if let stateObserver { NotificationCenter.default.removeObserver(stateObserver) }
        stateObserver = nil
        panel.appWillClose()
        PocketWatchLink.shared.sendClosed()
    }

    // MARK: The Apple Watch

    private var stateObserver: NSObjectProtocol?
    /// Transmitting was enabled at the last state change: when it goes
    /// off by itself, the QSO is over or nobody answered.
    private var wasEnabled = false
    private var lastStatus: WatchStatus?

    private var radio: Radio { AppModel.shared.radio }

    private func sendToWatch() {
        let ftx = panel.ftx
        PocketWatchLink.shared.send(log: panel.messageLog, band: ftx.currentBand?.name,
                                    mode: ftx.ftxProtocol.name,
                                    bands: ftx.bands.map(\.name),
                                    modes: FTxProtocol.allCases.map(\.name),
                                    powerPercent: radio.levels[.rfPower])
        sendStatus()
    }

    /// FTxSession's stateChanged: the state to the Watch, and the end of
    /// transmitting as an event (QSO logged, or no answer).
    private func ftxStateChanged(info: String?) {
        let ftx = panel.ftx
        if let info { PocketWatchLink.shared.send(event: "info", text: info) }
        if wasEnabled, !ftx.txEnabled {
            let dx = ftx.qso.dxCall ?? ""
            if ftx.qso.isFinished {
                PocketWatchLink.shared.send(event: "logged", text: "QSO with \(dx) logged")
            } else if ftx.qso.repeats >= FTxQSO.maxRepeats {
                let what = ftx.qso.step == .tx6 ? "CQ" : dx
                PocketWatchLink.shared.send(event: "watchdog",
                                            text: "\(what): no answer after \(FTxQSO.maxRepeats) tries")
            }
        }
        wasEnabled = ftx.txEnabled
        sendStatus()
    }

    /// The state, if it changed.
    private func sendStatus() {
        let s = watchStatus()
        guard s != lastStatus else { return }
        lastStatus = s
        PocketWatchLink.shared.send(status: s)
    }

    private func watchStatus() -> WatchStatus {
        let ftx = panel.ftx
        var s = WatchStatus()
        s.maxTries = FTxQSO.maxRepeats
        if let e = transmitError() {
            s.state = .error
            s.error = e.reason
            s.fix = e.fix
            return s
        }
        guard ftx.txEnabled, let step = ftx.qso.step else { return s }
        let cq = step == .tx6
        s.dx = cq ? "" : (ftx.qso.dxCall ?? "")
        s.tries = ftx.qso.repeats
        if ftx.transmitting {
            s.state = cq ? .txCQ : .txCall
        } else {
            s.state = cq ? .cqArmed : .callArmed
        }
        return s
    }

    /// The Watch's waterfall sheet open: the rows go on to it, with the
    /// TX and RX markers, Hold freq. and the RF power.
    private func streamWaterfall(_ on: Bool) {
        guard on else {
            panel.onWaterfallRows = nil
            PocketWatchLink.shared.stopWaterfall()
            return
        }
        panel.onWaterfallRows = { [weak self] rows in
            guard let self else { return }
            let ftx = self.panel.ftx
            PocketWatchLink.shared.sendWaterfall(rows, txHz: ftx.txHz, rxHz: ftx.dxFrequency,
                                                 signalHz: ftx.ftxProtocol.signalWidthHz,
                                                 holdFreq: ftx.holdFreq,
                                                 powerPercent: self.radio.levels[.rfPower])
        }
    }

    /// Why the radio can't transmit FT8 now, and what to do (nil: it can).
    private func transmitError() -> (reason: String, fix: String)? {
        if !radio.state.isConnected {
            return ("The radio is not connected", "Connect to the radio in Shack 6100 on the iPhone.")
        }
        if !radio.hasFirmwareExtensions {
            return ("The radio's firmware is not 1KO125", "Install the 1KO125 firmware on the radio.")
        }
        if panel.ftx.qso.myCall.isEmpty {
            return ("Your callsign is not set on the radio", "Set your callsign in the radio's settings.")
        }
        if !radio.canTransmit {
            return ("The radio can't transmit in this mode", "Open FT8 again in Shack 6100 on the iPhone.")
        }
        return nil
    }

    /// A command from the Watch. CQ and answers only when not
    /// transmitting, with Auto on (the Watch can't follow the QSO by hand).
    private func perform(_ command: WatchCommand) {
        let ftx = panel.ftx
        switch command {
        case .callCQ:
            guard !ftx.txEnabled, transmitError() == nil else { return sendStatus() }
            ftx.auto = true
            panel.callCQ()
        case .halt:
            panel.halt()
        case .answer(let id):
            guard !ftx.txEnabled, transmitError() == nil else { return sendStatus() }
            for row in panel.messageLog.rows {
                guard case .message(let time, let d, let m, _, let isTX) = row, !isTX,
                      PocketWatchLink.rowID(time: time, text: m.text) == id else { continue }
                ftx.auto = true
                ftx.answer(m, decode: d, slotStart: time)
                break
            }
        case .band(let name):
            guard let band = ftx.bands.first(where: { $0.name == name }) else { return }
            ftx.choose(band: band)
        case .mode(let name):
            guard let p = FTxProtocol.allCases.first(where: { $0.name == name }) else { return }
            panel.selectProtocol(p)
        case .waterfall(let on):
            streamWaterfall(on)
            return
        case .txHz(let hz):
            panel.setTXHz(hz)
            return
        case .holdFreq(let on):
            panel.setHoldFreq(on)
            return
        case .power(let p):
            radio.setLevel(.rfPower, percent: p)
        }
        sendToWatch()
    }
}

/// The PSK Reporter map in a sheet (the FTx panel builds it here).
@MainActor
final class PocketMapViewController: UIViewController {
    private weak var panel: FTxContextViewController?

    static func present(panel: FTxContextViewController, in host: UIViewController) {
        let vc = PocketMapViewController()
        vc.panel = panel
        vc.modalPresentationStyle = .pageSheet
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        host.present(vc, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let container = UIView(frame: view.bounds.inset(by: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)))
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(container)
        panel?.showMap(in: container)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        panel?.layOutMap()
    }
}
