import Foundation
import X6100Kit

/// The FT8/FT4/FT2 app without its views, shared by the Mac and the iPad:
/// it decodes the receive audio (FTxReceiver), makes the audio waterfall's
/// rows (AudioWaterfall), runs the QSO (FTxQSO), transmits in our slots with
/// the ALC loop, keeps the mode, band and options, and collects PSK
/// Reporter's spots. The views get what to show through the `on…`
/// callbacks; the TX bar follows `stateChanged`.
///
/// While it runs (`start` … `stop`) the radio is in USB-D with DSP off and
/// a 100–3100 Hz filter (AppModel's settings session), on the dial
/// frequency of the chosen band.
///
/// - `answer`: answer a decoded message's sender (the DX station) in the
///   other slots.
/// - Auto: the QSO moves on by itself as the DX station answers, up to
///   RR73 / 73, then transmitting stops.
/// - Hold Freq.: transmit on the TX marker; off, transmit on the DX
///   station's frequency (the marker moves there).
@MainActor
public final class FTxSession: RadioObserver {
    /// Posted when the transmit state changes (for the TX bar); userInfo
    /// "info": a message to show.
    public static let stateChanged = Notification.Name("X6100FTxTransmitStateChanged")
    public static let radioMode = OperatingMode.usbData

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    // MARK: What the views get

    /// New audio waterfall rows (main thread).
    public var onRows: (([AudioWaterfall.Row]) -> Void)?
    /// A slot decoded, with the band it was heard on.
    public var onResult: ((FTxSlotResult, String?) -> Void)?
    /// A transmission started: its text, slot and audio frequency.
    public var onTransmission: ((String, Double, Int) -> Void)?
    /// The TX frequency moved (to the DX station's, without Hold Freq.).
    public var onTXFrequency: ((Int) -> Void)?
    /// The DX station's frequency (the RX marker), nil when there is none.
    public var onRXFrequency: ((Int?) -> Void)?
    /// The radio's frequency or the mode changed: the band shown.
    public var onBand: (() -> Void)?
    /// The station (callsign, locator) is known or changed.
    public var onStation: (() -> Void)?
    /// New PSK Reporter spots, or the feed's state.
    public var onSpots: (() -> Void)?
    public var onPSKState: ((String) -> Void)?
    /// Audio columns of the waterfall (the view's width).
    public var columns: Int {
        get { analyzer.columns }
        set { analyzer.columns = newValue }
    }

    // MARK: Settings

    private enum Key {
        static let protocolKey = "FTxProtocol"
        static let txHz = "FTxTXHz"
        static let auto = "FTxAuto"
        static let holdFreq = "FTxHoldFreq"
        static let showAll = "FTxShowAll"
        static func band(_ p: FTxProtocol) -> String { "FTxBand.\(p.name)" }
    }

    public private(set) var ftxProtocol: FTxProtocol
    public private(set) var txHz: Int
    public var auto: Bool {
        didSet { UserDefaults.standard.set(auto, forKey: Key.auto) }
    }
    public var holdFreq: Bool {
        didSet {
            UserDefaults.standard.set(holdFreq, forKey: Key.holdFreq)
            if !holdFreq { qsoChanged() }
        }
    }
    /// The message list shows everything, or only CQ and what concerns us.
    public var showAll: Bool {
        get { UserDefaults.standard.object(forKey: Key.showAll) == nil ? true : UserDefaults.standard.bool(forKey: Key.showAll) }
        set { UserDefaults.standard.set(newValue, forKey: Key.showAll) }
    }

    // MARK: State

    public private(set) var qso = FTxQSO(myCall: "", myGrid: "")
    /// Transmit when the slot comes (the TX bar's Enable TX).
    public private(set) var txEnabled = false
    public private(set) var transmitting = false
    /// Where the DX station transmits (Hz audio), from its last message.
    public private(set) var dxFrequency: Int?

    private let analyzer = AudioWaterfall(low: FTx.shownLow, high: FTx.shownHigh)
    private var receiver: FTxReceiver?
    private var timer: Timer?
    private var running = false
    private var dxObserver: NSObjectProtocol?
    /// The slot we transmitted in last.
    private var lastTXSlot: Double?
    /// The last slot decoded (a reply waits for it).
    private var lastDecodedSlot: Double?
    /// The QSO being logged: its DX station, when it started, whether it is
    /// in the log already, the audio frequency of our last transmission.
    private var qsoDX: String?
    private var qsoStart = Date()
    private var qsoLogged = false
    private var lastTXAudioHz: Int?
    /// The ALC loop: dB taken off the level during this transmission, when
    /// the signal started, when it was last corrected.
    private var alcOffset = 0.0
    private var signalStart = 0.0
    private var lastCorrection = 0.0

    public init() {
        let d = UserDefaults.standard
        let p = FTxProtocol(rawValue: d.integer(forKey: Key.protocolKey)) ?? .ft8
        ftxProtocol = p
        let saved = d.object(forKey: Key.txHz) == nil ? FTx.defaultTXHz : d.integer(forKey: Key.txHz)
        txHz = FTx.clampTX(saved, for: p)
        auto = d.object(forKey: Key.auto) == nil ? true : d.bool(forKey: Key.auto)
        holdFreq = d.object(forKey: Key.holdFreq) == nil ? true : d.bool(forKey: Key.holdFreq)
    }

    // MARK: Start, stop

    /// Takes the radio's audio and settings, tunes to the band.
    public func start() {
        guard !running else { return }
        running = true
        // The country list takes a moment to read: not on the main thread.
        DispatchQueue.global(qos: .utility).async { _ = DXCC.shared }

        let ref = WeakRef(self)
        let receiver = FTxReceiver { result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ref.value?.received(result) }
            }
        }
        receiver.ftxProtocol = ftxProtocol
        self.receiver = receiver

        let analyzer = self.analyzer
        radio.audio.setSink { samples in
            // The time the audio was on the air, from the receiver's clock.
            let end = receiver.process(samples, arrival: Date().timeIntervalSince1970)
            let rows = analyzer.process(samples, endTime: end)
            guard !rows.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self = ref.value, self.running else { return }
                    self.onRows?(rows)
                }
            }
        }

        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        dxObserver = NotificationCenter.default.addObserver(forName: AppModel.dxCallChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onStation?() }
        }
        radio.addObserver(self)
        startPSKReporter()
        updateStation()

        model.session.enter(mode: Self.radioMode, filter: FTx.filter)
        tune(to: savedOrClosestBand())
    }

    /// Gives the radio back: off the air, audio and settings released.
    public func stop() {
        guard running else { return }
        running = false
        timer?.invalidate()
        timer = nil
        stopPSKReporter()
        if transmitting || radio.transmitSource == .audio { radio.stopTransmit() }
        radio.audio.setSink(nil)
        radio.removeObserver(self)
        if let dxObserver { NotificationCenter.default.removeObserver(dxObserver) }
        dxObserver = nil
        model.session.exit()
    }

    // MARK: Mode and band

    public var bands: [FTxBand] { FTx.bands(for: ftxProtocol) }

    /// The band whose dial frequency the radio is on, if any.
    public var currentBand: FTxBand? {
        bands.first { $0.dialHz == radio.frequency }
    }

    /// The band last used with this mode; else the one closest to where
    /// the radio is; else 20 m.
    private func savedOrClosestBand() -> FTxBand {
        let bands = self.bands
        if let name = UserDefaults.standard.string(forKey: Key.band(ftxProtocol)),
           let b = bands.first(where: { $0.name == name }) { return b }
        if let f = radio.frequency, let b = FTx.closestBand(to: f, for: ftxProtocol) { return b }
        return bands.first { $0.name == "20m" } ?? bands[0]
    }

    public func tune(to band: FTxBand) {
        UserDefaults.standard.set(band.name, forKey: Key.band(ftxProtocol))
        if radio.frequency != band.dialHz { radio.setFrequency(band.dialHz) }
        onBand?()
        onSpots?()
    }

    /// Another band: off the air first.
    public func choose(band: FTxBand) {
        halt()
        tune(to: band)
    }

    /// FT8 / FT4 / FT2: the same band in the new mode if it has it, else
    /// its last one.
    public func setProtocol(_ p: FTxProtocol) {
        guard p != ftxProtocol else { return }
        halt()
        let current = currentBand
        ftxProtocol = p
        receiver?.ftxProtocol = p
        lastDecodedSlot = nil
        UserDefaults.standard.set(p.rawValue, forKey: Key.protocolKey)
        let band = current.flatMap { c in bands.first { $0.name == c.name } } ?? savedOrClosestBand()
        setTXHz(FTx.clampTX(txHz, for: p))
        onTXFrequency?(txHz)
        tune(to: band)
    }

    /// The TX marker moved (dragged on the waterfall).
    public func setTXHz(_ hz: Int) {
        txHz = hz
        UserDefaults.standard.set(hz, forKey: Key.txHz)
    }

    // MARK: Messages and QSO

    private func received(_ result: FTxSlotResult) {
        guard running, result.ftxProtocol == ftxProtocol else { return }
        lastDecodedSlot = result.slotStart
        onResult?(result, currentBand?.name)

        // The QSO moves on (Auto), and follows the DX station's frequency.
        let odd = ftxProtocol.slot(at: result.slotStart + 0.1).isOdd
        var changed = false
        for d in result.decodes {
            let m = FTxMessage(d.text)
            if qso.heard(m, snr: d.snr, odd: odd, auto: auto) { changed = true }
            let dx = qso.dxCall ?? model.dxCall
            if !dx.isEmpty, m.isSent(by: dx) { dxFrequency = d.frequency }
        }
        if changed { qsoChanged() }
        onRXFrequency?(dxFrequency)
    }

    /// Answer this station (double-click on the Mac, tap on the iPad).
    public func answer(_ m: FTxMessage, decode d: FTxDecode, slotStart: Double) {
        guard let from = m.from, from != "<...>" else { return }
        guard !qso.myCall.isEmpty else {
            info("Your callsign is not set on the radio")
            return
        }
        let odd = ftxProtocol.slot(at: slotStart + 0.1).isOdd
        dxFrequency = d.frequency
        qso.answer(m, snr: d.snr, odd: odd)
        guard qso.step != nil else { return }
        setTXEnabled(true)
        qsoChanged()
    }

    /// Calls CQ, from the next slot.
    public func callCQ() {
        guard !qso.myCall.isEmpty else {
            info("Your callsign is not set on the radio")
            return
        }
        let s = ftxProtocol.slot(at: Date().timeIntervalSince1970)
        // This slot if there is still time to start in it, else the next.
        let odd = s.secondsInto <= maxLate ? s.isOdd : !s.isOdd
        dxFrequency = nil
        qso.callCQ(odd: odd)
        setTXEnabled(true)
        qsoChanged()
    }

    /// Tx1…Tx6 chosen by hand.
    public func choose(step s: FTxQSO.Step) {
        guard !qso.text(of: s).isEmpty else { return }
        qso.choose(s)
        qsoChanged()
    }

    /// The QSO's DX station, message or step changed.
    private func qsoChanged() {
        if qso.dxCall != qsoDX {
            // Another station: another QSO for the log.
            qsoDX = qso.dxCall
            qsoStart = Date()
            qsoLogged = false
        }
        let dx = qso.dxCall ?? ""
        if model.dxCall != dx { model.dxCall = dx }
        if !holdFreq, let f = dxFrequency, qso.dxCall != nil {
            // Transmit where the DX station is.
            let hz = FTx.clampTX(f, for: ftxProtocol)
            if hz != txHz {
                setTXHz(hz)
                onTXFrequency?(hz)
            }
        }
        onRXFrequency?(qso.dxCall == nil ? nil : dxFrequency)
        notifyState()
    }

    private func updateStation() {
        let call = radio.station?.callsign ?? ""
        let grid = radio.station?.locator ?? ""
        receiver?.ownCall = call
        qso.myCall = call.uppercased()
        qso.myGrid = String(grid.uppercased().prefix(4))
        if running { restartPSKReporter(call: call) }
        onStation?()
        onSpots?()
        notifyState()
    }

    // MARK: TX bar

    /// The TX bar's Enable TX.
    public func setTXEnabled(_ on: Bool) {
        txEnabled = on && qso.step != nil
        notifyState()
    }

    /// The TX bar's Halt: off the air now, and transmitting disabled.
    public func halt() {
        txEnabled = false
        if transmitting { radio.stopTransmit() }
        notifyState()
    }

    /// For the TX bar: what is going on.
    public var statusText: String {
        if transmitting { return "TX  \(qso.currentText)" }
        guard txEnabled, qso.step != nil else { return qso.isFinished ? "QSO over" : "" }
        return "Next (\(qso.txOdd ? "odd" : "even")): \(qso.currentText)"
    }

    public var canEnableTX: Bool { qso.step != nil }

    private func notifyState() {
        NotificationCenter.default.post(name: Self.stateChanged, object: self)
    }

    private func info(_ text: String) {
        NotificationCenter.default.post(name: Self.stateChanged, object: self, userInfo: ["info": text])
    }

    // MARK: The transmitter

    /// How late into its slot a transmission may still start (s).
    private var maxLate: Double {
        switch ftxProtocol {
        case .ft8: return 1.5
        case .ft4: return 0.8
        case .ft2: return 0.4
        }
    }

    /// Every 50 ms: start transmitting when our slot comes.
    private func tick() {
        guard running, txEnabled, !transmitting, qso.step != nil else { return }
        guard radio.canTransmit, !radio.transmitRequested, !radio.isBusy else { return }
        let p = ftxProtocol
        let now = Date().timeIntervalSince1970
        let s = p.slot(at: now)
        let slotStart = p.slotStart(at: now)
        guard s.isOdd == qso.txOdd, s.secondsInto <= maxLate,
              lastTXSlot.map({ abs($0 - slotStart) > 0.01 }) ?? true else { return }
        // A reply waits a little for the decode of the slot just ended
        // (FT2 and FT4: it comes just after this slot starts).
        if s.secondsInto < 0.3, (lastDecodedSlot ?? 0) < slotStart - p.slotSeconds - 0.01 { return }

        let text = qso.currentText
        let frequency = holdFreq ? txHz : FTx.clampTX(dxFrequency ?? txHz, for: p)
        let rate = radio.transmitSampleRate
        guard let audio = FTxModulator.audio(for: text, protocol: p, frequency: Double(frequency),
                                             sampleRate: Int(rate)) else {
            info("Cannot send “\(text)”")
            halt()
            return
        }
        // The signal starts 0.5 s into the slot: silence until then, or
        // the part already late left out.
        let offset = Int(((FTxCodec.startOffset - s.secondsInto) * rate).rounded())
        let amplitude = model.transmitAmplitude()
        var samples = [Int16](repeating: 0, count: max(offset, 0))
        samples.reserveCapacity(samples.count + audio.count)
        for v in audio.dropFirst(max(-offset, 0)) {
            samples.append(Int16(max(-32767, min(32767, Double(v) * amplitude))))
        }

        radio.startTransmit(.audio(samples))
        guard radio.transmitRequested else {
            info("Transmit refused")
            return
        }
        transmitting = true
        alcOffset = 0
        lastCorrection = 0
        signalStart = now + max(Double(offset), 0) / rate
        lastTXSlot = slotStart
        lastTXAudioHz = frequency
        receiver?.skip(slotStart: slotStart)
        onTransmission?(text, slotStart, frequency)
        notifyState()
    }

    /// The transmission ended (played, or stopped).
    private func transmissionEnded() {
        guard transmitting else { return }
        transmitting = false
        // What the ALC loop found is the level for next time.
        if alcOffset != 0 {
            model.digitalLevelDB = ((model.digitalLevelDB + alcOffset) * 2).rounded() / 2
            alcOffset = 0
        }
        let step = qso.step
        if !qso.sent() { txEnabled = false }
        // RR73 or 73 sent: the QSO goes in the log (once), as WSJT-X.
        if step == .tx4 || step == .tx5 { logQSO() }
        notifyState()
    }

    /// The QSO in the log (ADIFLog.ft8URL).
    private func logQSO() {
        guard !qsoLogged, let dx = qso.dxCall, !qso.myCall.isEmpty else { return }
        qsoLogged = true
        let dial = radio.frequency ?? currentBand?.dialHz ?? 0
        let locator = radio.station?.locator ?? ""
        let q = LoggedQSO(call: dx, grid: qso.dxGrid, mode: ftxProtocol.name,
                          reportSent: qso.reportSent.map(FTxQSO.report), reportReceived: qso.reportReceived,
                          timeOn: qsoStart, timeOff: Date(), frequency: dial + (lastTXAudioHz ?? txHz),
                          myCall: qso.myCall, myGrid: locator.isEmpty ? qso.myGrid : locator)
        ADIFLog.append(q)
        info("Logged \(dx)")
    }

    // MARK: PSK Reporter

    #if canImport(Network)
    private let pskReporter = PSKReporterClient()
    /// The spots of the last 30 minutes, kept until quitting.
    private static var allSpots: [PSKSpot] = []
    #endif
    private static let spotWindow = 30.0 * 60

    private func startPSKReporter() {
        #if canImport(Network)
        let ref = WeakRef(self)
        pskReporter.onSpot = { spot in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ref.value?.spotted(spot) }
            }
        }
        pskReporter.onState = { state in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ref.value?.onPSKState?(state) }
            }
        }
        #endif
    }

    private func restartPSKReporter(call: String) {
        #if canImport(Network)
        pskReporter.start(call: call)
        #endif
    }

    private func stopPSKReporter() {
        #if canImport(Network)
        pskReporter.stop()
        #endif
    }

    #if canImport(Network)
    private func spotted(_ spot: PSKSpot) {
        guard !Self.allSpots.contains(where: { $0.sequence == spot.sequence }) else { return }
        Self.allSpots.append(spot)
        onSpots?()
    }

    /// Who hears you: the spots of the band and mode in use, from the last
    /// 30 minutes.
    public var spots: [PSKSpot] {
        let now = Date().timeIntervalSince1970
        Self.allSpots.removeAll { now - $0.time > Self.spotWindow }
        guard let band = currentBand?.name else { return [] }
        let mode = ftxProtocol.name
        return Self.allSpots.filter { $0.band == band && $0.mode == mode }
    }
    #endif

    // MARK: RadioObserver

    public func radioDidUpdateFrequency(_ radio: Radio) {
        onBand?()
        onSpots?()
    }

    public func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected {
            txEnabled = false
            transmissionEnded()
        }
    }

    public func radioDidUpdateStation(_ radio: Radio) {
        updateStation()
    }

    public func radioDidUpdateTransmit(_ radio: Radio) {
        if transmitting, !radio.transmitRequested { transmissionEnded() }
        notifyState()
    }

    public func radio(_ radio: Radio, transmitDidStop reason: String) {
        info(reason)
        if transmitting { transmissionEnded() }
    }

    /// The ALC loop, both ways, at most every 0.4 s (the ALC reading
    /// follows the audio with some delay); the first second of the signal
    /// is left to settle.
    /// - ALC above 0.5: the audio comes down as in the radio's FT8 app
    ///   (tx_worker.c), by its formula, 40% at a time.
    /// - ALC at 0: the audio may be too low for the set power, so it goes
    ///   up (1.5 dB a step at 0.0, 0.5 dB at 0.1) until the ALC just
    ///   starts to move. Between 0.2 and 0.5 the level is right.
    public func radioDidUpdateTXMeter(_ radio: Radio) {
        guard transmitting, let m = radio.txMeter, m.isTransmitting else { return }
        let now = Date().timeIntervalSince1970
        guard now >= signalStart + 1, now >= lastCorrection + 0.4 else { return }
        let alc = min(m.alc, 10.5)
        var offset = alcOffset
        if alc > 0.5 {
            offset += (log10(log10(11.1 - alc)) * 20 - 0.38) * 0.4
        } else if alc < 0.15 {
            offset += alc < 0.05 ? 1.5 : 0.5
        } else {
            return
        }
        let range = AppModel.digitalLevelRange
        offset = min(max(offset, range.lowerBound - model.digitalLevelDB), range.upperBound - model.digitalLevelDB)
        guard offset != alcOffset else { return }
        lastCorrection = now
        alcOffset = offset
        model.setTransmitALC(dB: alcOffset)
    }
}
