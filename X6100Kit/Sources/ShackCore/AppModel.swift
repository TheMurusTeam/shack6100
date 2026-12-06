import Foundation
import X6100Kit

/// State shared by all panels: the radio and the user's settings.
/// One instance for the whole app (`AppModel.shared`).
@MainActor
public final class AppModel {
    public static let shared = AppModel()

    public let radio = Radio()

    private enum Key {
        static let host = "RadioHost"
        static let step = "TuningStep"
        static let volume = "Volume"
        static let muted = "Muted"
        static let micGain = "MicGainDB"
        static let digitalLevel = "DigitalTXLevelDB"
        static let macNNR = "MacNeuralNoiseReductionDB"
    }

    private let defaults = UserDefaults.standard

    private init() {
        radio.volume = volume
        radio.isMuted = isMuted
        radio.micGainDB = micGainDB
    }

    /// The computer is going to sleep (the iPad app: going to the
    /// background): never leave the radio transmitting (it would also drop
    /// it after 3 s without audio). The app calls it.
    public func prepareForSleep() {
        radio.setTransmit(false)
    }

    // MARK: Settings

    public var host: String {
        get { defaults.string(forKey: Key.host) ?? "" }
        set { defaults.set(newValue, forKey: Key.host) }
    }

    /// Tuning step in Hz, used by the dial arrows, the scope wheel and
    /// click-to-tune.
    public var step: Int {
        get { let v = defaults.integer(forKey: Key.step); return v > 0 ? v : 100 }
        set { defaults.set(max(newValue, 1), forKey: Key.step) }
    }

    public var volume: Float {
        get { defaults.object(forKey: Key.volume) == nil ? 0.8 : defaults.float(forKey: Key.volume) }
        set { defaults.set(newValue, forKey: Key.volume); radio.volume = newValue }
    }

    public var isMuted: Bool {
        get { defaults.bool(forKey: Key.muted) }
        set { defaults.set(newValue, forKey: Key.muted); radio.isMuted = newValue }
    }

    /// Microphone gain for phone, in dB (Radio.micGainRange), 0 = as is.
    public var micGainDB: Double {
        get { defaults.double(forKey: Key.micGain) }
        set {
            let r = Radio.micGainRange
            let v = min(max(newValue, r.lowerBound), r.upperBound)
            defaults.set(v, forKey: Key.micGain)
            radio.micGainDB = v
        }
    }

    /// Audio level of the digital modes' transmit audio (RTTY…), in dB
    /// below full scale: −60…0, −10 if never set. It sets how hard the
    /// radio is driven: too high and the ALC squeezes the signal. Changed
    /// while a transmission plays, it applies at once (radio.transmitGain).
    public var digitalLevelDB: Double {
        get { defaults.object(forKey: Key.digitalLevel) == nil ? -10 : defaults.double(forKey: Key.digitalLevel) }
        set {
            defaults.set(min(max(newValue, Self.digitalLevelRange.lowerBound), Self.digitalLevelRange.upperBound),
                         forKey: Key.digitalLevel)
            updateTransmitGain()
        }
    }
    public static let digitalLevelRange: ClosedRange<Double> = -60...0

    /// The level the transmission on the air was made with (by
    /// `transmitLevelGain()`), and the ALC loop's correction on top (FT8,
    /// SSTV): what the level slider and the loop change while it plays.
    private var transmitBaseLevelDB: Double?
    private var transmitALCDB: Double = 0

    /// Gain (0…1) for the samples of a new transmission, from
    /// `digitalLevelDB`; call it when making them, just before transmitting.
    public func transmitLevelGain() -> Double {
        transmitBaseLevelDB = digitalLevelDB
        transmitALCDB = 0
        return pow(10, digitalLevelDB / 20)
    }

    /// Peak sample value for a new transmission (see `transmitLevelGain()`).
    public func transmitAmplitude() -> Double { 32_000 * transmitLevelGain() }

    /// The ALC loop's correction (dB) for the transmission on the air.
    public func setTransmitALC(dB: Double) {
        transmitALCDB = dB
        updateTransmitGain()
    }

    /// Level moved since the transmission was made, plus the ALC's
    /// correction: applied while it plays.
    private func updateTransmitGain() {
        guard let base = transmitBaseLevelDB, radio.transmitRequested, radio.transmitSource == .audio else { return }
        radio.transmitGain.set(dB: digitalLevelDB - base + transmitALCDB)
    }

    /// The other station's callsign (the DX field of the keyboard modes'
    /// TX bar): `<CALL>` in the macros. Not saved: it belongs to a QSO.
    public var dxCall = "" {
        didSet {
            guard dxCall != oldValue else { return }
            NotificationCenter.default.post(name: AppModel.dxCallChanged, object: self)
        }
    }
    public static let dxCallChanged = Notification.Name("X6100DXCallChanged")

    // MARK: App noise reduction

    /// Noise reduction of what is heard, done in the app: the AINR button.
    /// The app gives the reducer at launch (Mac: WDSPDenoiser's
    /// NeuralNoiseReducer); without one AINR stays off. Off at every
    /// launch; the amount is saved.
    public var makeNoiseReducer: ((_ reductionDB: Double) -> any NoiseReducer)?
    public private(set) var noiseReduction = false
    public static let noiseReductionChanged = Notification.Name("X6100MacNRChanged")
    /// The amount's range, in dB.
    public static let noiseReductionRange: ClosedRange<Double> = 0...50
    private var reducer: (any NoiseReducer)?

    public func setNoiseReduction(_ on: Bool) {
        guard on != noiseReduction else { return }
        if on, reducer == nil { reducer = makeNoiseReducer?(noiseReductionDB) }
        guard !on || reducer != nil else { return }
        noiseReduction = on
        reducer?.reductionDB = noiseReductionDB
        radio.setNoiseReducer(on ? reducer : nil)
        NotificationCenter.default.post(name: Self.noiseReductionChanged, object: self)
    }

    /// Most the noise is lowered, in dB (noiseReductionRange, 40 if never set).
    public var noiseReductionDB: Double {
        get { defaults.object(forKey: Key.macNNR) == nil ? 40 : defaults.double(forKey: Key.macNNR) }
        set {
            let r = Self.noiseReductionRange
            let v = min(max(newValue, r.lowerBound), r.upperBound)
            defaults.set(v, forKey: Key.macNNR)
            reducer?.reductionDB = v
        }
    }

    // MARK: Connection

    public func connect(to host: String) {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        self.host = host
        radio.connect(using: LANTransport(configuration: .init(host: host)))
    }

    /// The app open (set by the main window with `isDigitalApp`).
    public var app: RadioApp = .voice

    /// A digital app (RTTY, FT8…) is open: it decides mode, filter and DSP,
    /// so the panels lock those controls. Its audio is tones, not speech:
    /// the AI noise reduction goes off (on the Mac and on the iPad alike).
    public var isDigitalApp = false {
        didSet {
            guard isDigitalApp != oldValue else { return }
            if isDigitalApp { setNoiseReduction(false) }
            NotificationCenter.default.post(name: AppModel.appKindChanged, object: self)
        }
    }
    public static let appKindChanged = Notification.Name("X6100AppKindChanged")

    /// Radio frequencies an app marks on the spectrum (the DSC tones).
    public var scopeMarkers: [Int] = [] {
        didSet { if scopeMarkers != oldValue { NotificationCenter.default.post(name: Self.scopeMarkersChanged, object: self) } }
    }
    public static let scopeMarkersChanged = Notification.Name("X6100ScopeMarkersChanged")

    /// The open app works on fixed dial frequencies (FT8/FT4/FT2): tuning
    /// is locked too.
    public var isFixedFrequencyApp = false {
        didSet {
            guard isFixedFrequencyApp != oldValue else { return }
            NotificationCenter.default.post(name: AppModel.appKindChanged, object: self)
        }
    }

    /// Radio set up for the open app (mode, filter, DSP), put back on going
    /// back to PHONE.
    public lazy var session: RadioSettingsSession = {
        let s = RadioSettingsSession(radio: radio)
        s.onFilterFailed = { edges in
            NotificationCenter.default.post(name: AppModel.filterFailed, object: nil,
                                            userInfo: ["low": edges.low, "high": edges.high])
        }
        return s
    }()
    /// The radio did not take the app's filter (userInfo "low", "high": Int Hz).
    public static let filterFailed = Notification.Name("X6100FilterFailed")

    /// Seconds `disconnect` needs before the connection actually closes.
    public var disconnectDelay: Double { session.isActive ? RadioSettingsSession.exitTime : 0 }

    /// Gives back the app's radio settings first, then disconnects.
    public func disconnect() {
        guard session.isActive else { return radio.disconnect() }
        session.exit()
        DispatchQueue.main.asyncAfter(deadline: .now() + RadioSettingsSession.exitTime) { [radio] in
            MainActor.assumeIsolated { radio.disconnect() }
        }
    }

    // MARK: Tuning

    public func snap(_ hz: Int) -> Int {
        Int((Double(hz) / Double(step)).rounded()) * step
    }

    public func tune(to hz: Int) {
        guard !isFixedFrequencyApp else { return }
        radio.setFrequency(snap(hz))
    }

    /// To a precise frequency (a DX spot), not rounded to the step.
    public func tune(exactly hz: Int) {
        guard !isFixedFrequencyApp else { return }
        radio.setFrequency(hz)
    }

    public func step(by steps: Int) {
        guard !isFixedFrequencyApp, let f = radio.frequency else { return }
        radio.setFrequency(snap(f + steps * step))
    }
}
