import Dispatch

/// Anything that wants to follow the radio: every panel of the Mac app
/// registers itself and implements only the calls it needs.
@MainActor
public protocol RadioObserver: AnyObject {
    func radio(_ radio: Radio, didChangeState state: TransportState)
    func radioDidUpdateFrequency(_ radio: Radio)
    func radioDidUpdateMode(_ radio: Radio)
    func radioDidUpdateFilter(_ radio: Radio)
    /// A new S-meter reading (`sMeter`), about 10 times a second.
    func radioDidUpdateMeter(_ radio: Radio)
    /// PRE / NB / NR (`functions`), RF gain / squelch (`levels`), the
    /// attenuator, the notch or the scope zoom changed.
    func radioDidUpdateControls(_ radio: Radio)
    func radio(_ radio: Radio, didReceive scope: ScopeFrame)
    /// The audio output could not start (no device, format refused…).
    func radio(_ radio: Radio, audioDidFail message: String)
    /// Transmitting started or stopped (`isTransmitting`, `transmitRequested`).
    func radioDidUpdateTransmit(_ radio: Radio)
    /// Transmitting could not start, or was stopped by the app (time limit,
    /// microphone lost, radio back in RX).
    func radio(_ radio: Radio, transmitDidStop reason: String)
    /// Microphone peak level 0…1, about 20 times a second while transmitting.
    func radio(_ radio: Radio, micLevel: Float)
    /// The station identity was read (`station`), or the firmware turned
    /// out not to have 7E 03 (`supportsStation == false`, `station` nil).
    func radioDidUpdateStation(_ radio: Radio)
    /// New transmit meter readings (`txMeter`): about 10 times a second
    /// while transmitting, once a second otherwise.
    func radioDidUpdateTXMeter(_ radio: Radio)
    /// `isBusy` changed: an app (or Settings…) was opened or closed on the
    /// radio.
    func radioDidUpdateBusy(_ radio: Radio)
    /// The firmware check after connecting is over (`hasFirmwareExtensions`
    /// true or false).
    func radioDidCheckFirmware(_ radio: Radio)
}

public extension RadioObserver {
    func radio(_ radio: Radio, didChangeState state: TransportState) {}
    func radioDidUpdateFrequency(_ radio: Radio) {}
    func radioDidUpdateMode(_ radio: Radio) {}
    func radioDidUpdateFilter(_ radio: Radio) {}
    func radioDidUpdateMeter(_ radio: Radio) {}
    func radioDidUpdateControls(_ radio: Radio) {}
    func radio(_ radio: Radio, didReceive scope: ScopeFrame) {}
    func radio(_ radio: Radio, audioDidFail message: String) {}
    func radioDidUpdateTransmit(_ radio: Radio) {}
    func radio(_ radio: Radio, transmitDidStop reason: String) {}
    func radio(_ radio: Radio, micLevel: Float) {}
    func radioDidUpdateStation(_ radio: Radio) {}
    func radioDidUpdateTXMeter(_ radio: Radio) {}
    func radioDidUpdateBusy(_ radio: Radio) {}
    func radioDidCheckFirmware(_ radio: Radio) {}
}

/// The state of the X6100 as the app sees it, and the commands that change
/// it. Independent of the transport and of the UI (AppKit or UIKit).
///
/// One instance lives as long as the app; each connection gets a new
/// transport. Lives on the main actor: every observer call happens on the
/// main thread.
@MainActor
public final class Radio {
    public private(set) var state: TransportState = .disconnected
    /// Dial frequency in Hz.
    public private(set) var frequency: Int?
    public private(set) var mode: OperatingMode?
    public private(set) var lastScope: ScopeFrame?
    /// IF filter width in Hz (1A 03). The radio does not announce filter
    /// changes, so it is read again every second.
    public private(set) var filterWidth: Int?
    private var filterCode: Int?
    /// Edges of the RX filter in audio Hz: read with 7E 01 on 1KO125,
    /// otherwise estimated from the mode, `filterWidth` and the CW pitch.
    /// Changes are announced with radioDidUpdateFilter.
    public private(set) var filterEdges: FilterEdges?
    /// Whether the radio answers 7E 01 (nil until known).
    public private(set) var supportsFilterEdges: Bool?
    /// When `filterEdges` was last read from the radio (7E 01 answer
    /// taken), in `Radio.now()` seconds; nil after a mode change or after
    /// the app set the filter, until the radio's answer.
    public private(set) var filterEdgesReadTime: Double?

    /// The clock of `filterEdgesReadTime` (seconds, monotonic).
    public nonisolated static func now() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1e9
    }
    private var exactEdges: FilterEdges?
    /// CW pitch in Hz, worked out from the exact filter edges in CW (the
    /// firmware keeps the CW filter centred on it). Not read with 14 09:
    /// the firmware's 14 09 handler falls through to the TX power case (a
    /// missing break), so it answers with the power, not the pitch.
    public private(set) var cwPitch: Int?
    private var pendingEdges: FilterEdges?
    private var lastEdgesSend = 0.0
    private var edgesFlushScheduled = false
    private var edgesHoldUntil = 0.0
    private static let edgesProbeTimeout = 2.0
    /// Received level in dBm (15 02), read every `meterInterval`.
    public private(set) var sMeter: Double?
    /// PRE, NB, NR as the radio reports them (read every second, since
    /// changes made on the radio are not announced).
    public private(set) var functions: [RadioFunction: Bool] = [:]
    /// RF gain and squelch, 0…100 as on the radio; TX power 1…100 (tenths
    /// of a watt). Read every second, so changes on the radio show.
    public private(set) var levels: [RadioLevel: Int] = [:]

    /// TX power in watts (0.1…10), nil until the radio answers.
    public var rfPowerWatts: Double? { levels[.rfPower].map { Double($0) / 10 } }
    /// Scope zoom (1, 2, 4, 8), as the scope frames show it (the radio
    /// keeps one per mode). Changes are announced with
    /// radioDidUpdateControls.
    public private(set) var scopeZoom: Int?
    private var scopeZoomHoldUntil = 0.0
    /// AGC (16 12), nil until the radio answers. 1KO125 ea2c860 or later:
    /// `supportsAGC` false when the radio answered NG (no AGC button).
    public private(set) var agc: AGCMode?
    public private(set) var supportsAGC: Bool?
    private var agcHoldUntil = 0.0
    /// The ATU (7E 06), nil until the radio answers. 1KO125 8642c4d or
    /// later: `supportsATU` false when the radio did not answer (no ATU
    /// button).
    public private(set) var atu: ATUState?
    public private(set) var supportsATU: Bool?
    private var atuHoldUntil = 0.0
    /// Attenuator (11), nil until the radio answers.
    public private(set) var attenuator: Bool?
    private var attenuatorHoldUntil = 0.0
    /// The notch (7E 02, 1KO125), nil until read or without support.
    public private(set) var notch: NotchState?
    /// Whether the radio answers 7E 02 (nil until known).
    public private(set) var supportsNotch: Bool?
    private var pendingNotch: NotchState?
    private var lastNotchSend = 0.0
    private var notchFlushScheduled = false
    private var notchHoldUntil = 0.0
    /// The station identity set on the radio (7E 03, 1KO125): read at
    /// connection and again with `readStation()`. Nil until all four
    /// fields have arrived, or without support.
    public private(set) var station: StationInfo?
    /// Whether the radio answers 7E 03 (nil until known).
    public private(set) var supportsStation: Bool?
    private var stationFields: [StationField: String] = [:]
    /// Power, SWR and ALC (7E 04, 1KO125), nil until read or without
    /// support. In RX it keeps the last transmission's values.
    public private(set) var txMeter: TXMeter?
    /// Whether the radio answers 7E 04 (nil until known).
    public private(set) var supportsTXMeter: Bool?
    /// Something other than the main screen is open on the radio (an app,
    /// Settings…): it may hold mode, filter and frequency, so the app
    /// pauses. Read once a second (7E 05, 1KO125); always false on
    /// firmware without it.
    public private(set) var isBusy = false
    /// 7E 05 answered (true) or not (false) after connecting; nil while
    /// checking. See `hasFirmwareExtensions`.
    public private(set) var supportsBusy: Bool?

    /// The firmware has the 1KO125 CAT extensions. Checked with 7E 05 (read
    /// only, ours alone, added after the network PTT was made to key the
    /// modem): without it a network PTT would put the radio's microphone on
    /// the air and stay keyed if the Mac went away. So without it, or until
    /// the check is over, the app does not transmit nor set the filter,
    /// notch or AGC.
    public var hasFirmwareExtensions: Bool { supportsBusy == true }
    private var stationRead = 0
    // After a change from the app, ignore readings for a moment: a poll
    // answered just before the change would flip the control back.
    private var functionHoldUntil: [RadioFunction: Double] = [:]
    private var levelHoldUntil: [RadioLevel: Double] = [:]
    private var pendingLevels: [RadioLevel: Int] = [:]
    private var lastLevelSend = 0.0
    private var levelFlushScheduled = false
    private static let controlHold = 0.8
    private var pollGeneration = 0
    private static let pollInterval = 1.0
    private static let meterInterval = 0.1

    /// Receive audio: packets in order, into the jitter buffer.
    public let audio = AudioReceiver()

    /// 0...1
    public var volume: Float = 0.8 { didSet { applyVolume() } }
    public var isMuted = false { didSet { applyVolume() } }

    /// X6100 receive coverage is 0.5–30 MHz and 50–54 MHz; the firmware
    /// clamps further, so the app only rejects nonsense.
    public static let frequencyRange = 100_000...60_000_000

    /// True while connected or trying to connect.
    public var isActive: Bool {
        switch state {
        case .disconnected, .failed: return false
        case .connecting, .connected: return true
        }
    }

    private struct WeakObserver {
        weak var value: RadioObserver?
    }

    private var observers: [WeakObserver] = []
    private var transport: RadioTransport?
    private var parser = CIVStreamParser()
    private var scope = ScopeAssembler()
    private var civMode: UInt8?
    private var dataFlag = false

    #if canImport(AVFoundation)
    private var output: AudioOutput?
    private var input: AudioInput?
    #endif

    // Transmit: the app's request and what the radio reports.
    /// The app asked to transmit (TX button on).
    public private(set) var transmitRequested = false
    /// The radio is transmitting (1C 00), whoever keyed it.
    public private(set) var isTransmitting = false
    /// When the app's transmission started (for the time display).
    public private(set) var transmitStartedAt: Double?
    /// Seconds since the app's transmission started, nil when not transmitting.
    public var transmitElapsed: Double? { transmitStartedAt.map { clock() - $0 } }
    /// Longest transmission from the app.
    public static let transmitLimit = 180.0
    /// Transmit audio chunk: 20 ms at the 16 kHz stream rate.
    private static let txChunk = 320
    /// Time for the audio already sent to reach the radio before PTT off.
    private static let txTail = 0.25
    /// Generated audio kept ahead of real time (see TransmitPacer).
    private static let txLead = 0.08
    /// After a generated transmission (SSTV, FT8, RTTY…), receive audio
    /// stays silent this long past the PTT off: the radio's stream reaches
    /// the Mac late, and until then it carries the monitor of what was
    /// still going out (the tail). Not after voice.
    private static let rxStreamDelay = 0.35
    /// Receive audio silent until this time (clock()), see rxStreamDelay.
    private var rxMutedUntil = 0.0
    private var pacer: TransmitPacer?
    private var txSession = 0
    private var lastMicNotify = 0.0

    // Tuning: the dial can move much faster than the radio should be
    // commanded, so set-frequency commands are coalesced, and the radio's
    // echoes of our own intermediate steps are ignored while tuning.
    private static let tuneInterval = 0.04
    private static let echoWindow = 0.4
    private var pendingFrequency: Int?
    private var lastFrequencySend = 0.0
    private var tuneFlushScheduled = false
    private var ignoreFrequencyUntil = 0.0
    private var ignoreModeUntil = 0.0

    public init() {}

    // MARK: Observers

    public func addObserver(_ observer: RadioObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
        observers.append(WeakObserver(value: observer))
    }

    public func removeObserver(_ observer: RadioObserver) {
        observers.removeAll { $0.value == nil || $0.value === observer }
    }

    private func notify(_ body: (RadioObserver) -> Void) {
        observers.removeAll { $0.value == nil }
        for observer in observers.compactMap(\.value) { body(observer) }
    }

    // MARK: Connection

    /// Connects through `transport`, replacing any previous connection.
    public func connect(using transport: RadioTransport) {
        self.transport?.disconnect()
        self.transport = transport
        parser = CIVStreamParser()
        scope = ScopeAssembler()
        frequency = nil
        mode = nil
        civMode = nil
        filterWidth = nil
        filterCode = nil
        filterEdges = nil
        supportsFilterEdges = nil
        exactEdges = nil
        filterEdgesReadTime = nil
        cwPitch = nil
        sMeter = nil
        functions = [:]
        levels = [:]
        attenuator = nil
        agc = nil
        supportsAGC = nil
        atu = nil
        supportsATU = nil
        scopeZoom = nil
        notch = nil
        supportsNotch = nil
        pendingNotch = nil
        station = nil
        supportsStation = nil
        txMeter = nil
        supportsTXMeter = nil
        if isBusy {
            isBusy = false
            notify { $0.radioDidUpdateBusy(self) }
        }
        supportsBusy = nil
        stationFields = [:]
        pendingLevels = [:]
        pendingEdges = nil
        lastScope = nil
        audio.reset()

        transport.setAudioHandler { [audio] samples, sequence in
            audio.receive(samples, sequence: sequence)
        }
        let id = ObjectIdentifier(transport)
        transport.connect(events: { [weak self] event in
            MainActor.assumeIsolated {
                // Ignore late events of a transport that was replaced.
                guard let self, let current = self.transport, ObjectIdentifier(current) == id else { return }
                self.handle(event)
            }
        }, on: .main)
    }

    public func disconnect() {
        guard let transport else { return }
        if transmitRequested {
            // Unkey first, without the tail: the session is about to end.
            stopSource()
            send(CIVCommand.setTransmit(false))
            endTransmitState()
        }
        if state.isConnected {
            send(CIVCommand.setScopeDataOutput(false))
        }
        transport.disconnect()
    }

    // MARK: Commands

    public func setFrequency(_ hz: Int) {
        guard state.isConnected else { return }
        let hz = min(max(hz, Self.frequencyRange.lowerBound), Self.frequencyRange.upperBound)
        guard hz != frequency else { return }
        frequency = hz
        notify { $0.radioDidUpdateFrequency(self) }
        pendingFrequency = hz
        ignoreFrequencyUntil = clock() + Self.echoWindow
        flushFrequency()
    }

    public func setMode(_ newMode: OperatingMode) {
        guard state.isConnected else { return }
        mode = newMode
        civMode = newMode.civMode
        if newMode.supportsDataFlag { dataFlag = newMode.isData }
        notify { $0.radioDidUpdateMode(self) }
        stopTransmitIfNoPhone()

        ignoreModeUntil = clock() + Self.echoWindow
        forgetFilter()
        send(CIVCommand.setMode(newMode))
        if newMode.supportsDataFlag {
            send(CIVCommand.setDataMode(newMode.isData))
        }
        // Read back what the radio actually did, once its echoes are over.
        after(Self.echoWindow + 0.05) { [weak self] in
            self?.send(CIVCommand.readSelectedMode())
            self?.readFilter()
        }
    }

    /// Switches PRE, NB or NR.
    public func setFunction(_ f: RadioFunction, on: Bool) {
        guard state.isConnected else { return }
        functions[f] = on
        functionHoldUntil[f] = clock() + Self.controlHold
        notify { $0.radioDidUpdateControls(self) }
        send(CIVCommand.setFunction(f, on))
    }

    /// Sets RF gain, squelch (0…100) or TX power (1…100: 0.1…10 W). Slider
    /// moves are coalesced like tuning, the last value always goes out.
    public func setLevel(_ l: RadioLevel, percent: Int) {
        guard state.isConnected else { return }
        let p = min(max(percent, l.range.lowerBound), l.range.upperBound)
        levels[l] = p
        levelHoldUntil[l] = clock() + Self.controlHold
        pendingLevels[l] = p
        notify { $0.radioDidUpdateControls(self) }
        flushLevels()
    }

    private func flushLevels() {
        guard !pendingLevels.isEmpty, state.isConnected else { return }
        let elapsed = clock() - lastLevelSend
        if elapsed < Self.tuneInterval {
            if !levelFlushScheduled {
                levelFlushScheduled = true
                after(Self.tuneInterval - elapsed) { [weak self] in
                    self?.levelFlushScheduled = false
                    self?.flushLevels()
                }
            }
            return
        }
        for (l, p) in pendingLevels {
            send(CIVCommand.setLevel(l, l.civValue(percent: p)))
            levelHoldUntil[l] = clock() + Self.controlHold
        }
        pendingLevels = [:]
        lastLevelSend = clock()
    }

    /// True when the filter can be changed from the app (1KO125 with 7E 01).
    public var canSetFilter: Bool {
        state.isConnected && hasFirmwareExtensions && supportsFilterEdges == true && mode != nil
    }

    /// Sets the RX filter edges (audio Hz). The radio applies the mode's
    /// rules (see `FilterGroup`) and the edges are read back. Drags are
    /// coalesced like tuning: the last value always goes out.
    public func setFilterEdges(_ edges: FilterEdges) {
        guard canSetFilter, edges.high > edges.low else { return }
        let e = FilterEdges(low: edges.low, high: edges.high)
        exactEdges = e
        pendingEdges = e
        filterEdgesReadTime = nil
        edgesHoldUntil = clock() + Self.controlHold
        updateFilter()
        flushEdges()
    }

    private func flushEdges() {
        guard let e = pendingEdges, state.isConnected else { return }
        let elapsed = clock() - lastEdgesSend
        if elapsed < Self.tuneInterval {
            if !edgesFlushScheduled {
                edgesFlushScheduled = true
                after(Self.tuneInterval - elapsed) { [weak self] in
                    self?.edgesFlushScheduled = false
                    self?.flushEdges()
                }
            }
            return
        }
        pendingEdges = nil
        lastEdgesSend = clock()
        edgesHoldUntil = clock() + Self.controlHold
        send(CIVCommand.setFilterEdges(low: e.low, high: e.high))
        // Then ask what the radio really set (CW / AM adjust the edges).
        after(Self.controlHold + 0.05) { [weak self] in
            guard let self, self.pendingEdges == nil, self.clock() >= self.edgesHoldUntil else { return }
            self.send(CIVCommand.readFilterEdges())
        }
    }

    /// Sets the scope zoom (1, 2, 4, 8). The radio keeps it for the
    /// current mode.
    public func setScopeZoom(_ zoom: Int) {
        guard state.isConnected else { return }
        let z = ScopeZoom.validate(zoom)
        scopeZoom = z
        // Frames already on their way still have the old span.
        scopeZoomHoldUntil = clock() + Self.controlHold
        notify { $0.radioDidUpdateControls(self) }
        send(CIVCommand.setScopeZoom(z))
    }

    /// Switches the attenuator.
    public func setAttenuator(_ on: Bool) {
        guard state.isConnected else { return }
        attenuator = on
        attenuatorHoldUntil = clock() + Self.controlHold
        notify { $0.radioDidUpdateControls(self) }
        send(CIVCommand.setAttenuator(on))
    }

    /// True when the AGC can be read and changed (1KO125 with 16 12).
    public var canSetAGC: Bool { state.isConnected && hasFirmwareExtensions && supportsAGC == true }

    /// Sets the AGC of the current VFO and band (as the radio's AGC key).
    public func setAGC(_ a: AGCMode) {
        guard canSetAGC else { return }
        agc = a
        agcHoldUntil = clock() + Self.controlHold
        notify { $0.radioDidUpdateControls(self) }
        send(CIVCommand.setAGC(a))
    }

    /// True when the ATU can be read and switched (1KO125 with 7E 06 and
    /// 1C 01).
    public var canSetATU: Bool { state.isConnected && hasFirmwareExtensions && supportsATU == true }

    /// ATU on or off, as the radio's ATU key (no tuning: nothing goes on
    /// the air). The tuning memory is read again just after.
    public func setATU(_ on: Bool) {
        guard canSetATU else { return }
        atu = ATUState(isOn: on, isTuned: on && (atu?.isTuned ?? false))
        atuHoldUntil = clock() + Self.controlHold
        notify { $0.radioDidUpdateControls(self) }
        send(CIVCommand.setATU(on))
        after(Self.controlHold + 0.1) { [weak self] in self?.send(CIVCommand.readATU()) }
    }

    /// True when the notch can be read and changed (1KO125 with 7E 02).
    public var canSetNotch: Bool { state.isConnected && hasFirmwareExtensions && supportsNotch == true && notch != nil }

    /// Sets the notch. Values are snapped to the radio's steps and ranges.
    /// Drags of the notch are coalesced like tuning: the last value always
    /// goes out.
    public func setNotch(_ n: NotchState) {
        guard canSetNotch else { return }
        let s = NotchState(isOn: n.isOn, isAuto: n.isAuto,
                           center: NotchState.snapCenter(n.center), width: NotchState.snapWidth(n.width))
        guard s != notch || pendingNotch != nil else { return }
        notch = s
        pendingNotch = s
        notchHoldUntil = clock() + Self.controlHold
        notify { $0.radioDidUpdateControls(self) }
        flushNotch()
    }

    private func flushNotch() {
        guard let n = pendingNotch, state.isConnected else { return }
        let elapsed = clock() - lastNotchSend
        if elapsed < Self.tuneInterval {
            if !notchFlushScheduled {
                notchFlushScheduled = true
                after(Self.tuneInterval - elapsed) { [weak self] in
                    self?.notchFlushScheduled = false
                    self?.flushNotch()
                }
            }
            return
        }
        pendingNotch = nil
        lastNotchSend = clock()
        notchHoldUntil = clock() + Self.controlHold
        send(CIVCommand.setNotch(n))
    }

    /// Modes the app can transmit in: everything but CW (the app sends
    /// audio, and CW has no audio input).
    public var canTransmit: Bool {
        guard state.isConnected, hasFirmwareExtensions, let mode else { return false }
        return mode != .cw && mode != .cwr
    }

    /// Noise reduction of what is heard, done in the app (nil: off). The
    /// decoders keep getting the original audio.
    public private(set) var noiseReducer: (any NoiseReducer)?

    public func setNoiseReducer(_ reducer: (any NoiseReducer)?) {
        noiseReducer = reducer
        guard let reducer else {
            audio.setPlaybackProcessor(nil)
            return
        }
        reducer.reset()
        audio.setPlaybackProcessor { reducer.process($0) }
    }

    /// Sample rate of the transmit audio: the stream's rate (16 kHz). The
    /// samples of `.audio` must be at this rate.
    public var transmitSampleRate: Double { Double(audio.buffer.sampleRate) }

    /// What is being transmitted, nil when the app is not transmitting.
    public private(set) var transmitSource: TransmitSource.Kind?

    /// Microphone gain in dB (phone), applied before the audio is sent;
    /// the microphone level shows the result. Can change while on the air.
    public var micGainDB: Double = 0 {
        didSet {
            #if canImport(AVFoundation)
            input?.gain = Self.linearGain(dB: micGainDB)
            #endif
        }
    }
    public nonisolated static let micGainRange: ClosedRange<Double> = -30...10

    nonisolated static func linearGain(dB: Double) -> Float {
        Float(toneExp(dB / 20 * 2.302585092994046))   // 10^(dB/20)
    }

    /// Seconds of generated audio being transmitted (`.audio`), nil for
    /// the microphone or when not transmitting.
    public private(set) var transmitDuration: Double?

    /// Phone from the microphone: on/off (the footer's TX button).
    public func setTransmit(_ on: Bool) {
        if on { startTransmit(.microphone) } else { stopTransmit() }
    }

    /// Starts transmitting: PTT on, then the source's audio goes to the
    /// radio, until `stopTransmit()`, the end of generated audio, the
    /// 3-minute limit, a change to CW, or a lost connection. Generated
    /// audio longer than the limit is refused.
    /// Gain applied to generated audio while it plays (FT8's ALC loop
    /// lowers it): 0 dB when a transmission starts.
    public let transmitGain = TransmitGain()

    public func startTransmit(_ source: TransmitSource) {
        guard !transmitRequested, canTransmit, !isBusy else { return }
        switch source {
        case .microphone:
            #if canImport(AVFoundation)
            let session = beginTransmitState(.microphone, duration: nil)
            Task { @MainActor [weak self] in
                let allowed = await AudioInput.requestAccess()
                guard let self, self.transmitRequested, self.txSession == session else { return }
                guard allowed else {
                    self.endTransmitState()
                    let reason = "No access to the microphone (System Settings → Privacy & Security → Microphone)"
                    self.notify { $0.radio(self, transmitDidStop: reason) }
                    return
                }
                self.startMicrophone(session: session)
            }
            #else
            let reason = "Transmitting from the microphone needs AVFoundation"
            notify { $0.radio(self, transmitDidStop: reason) }
            #endif

        case .audio(let samples):
            let duration = Double(samples.count) / transmitSampleRate
            guard duration <= Self.transmitLimit else {
                let reason = "Message too long: \(Int(duration.rounded())) s, the limit is 3 minutes"
                notify { $0.radio(self, transmitDidStop: reason) }
                return
            }
            guard let transport, !samples.isEmpty else { return }
            let session = beginTransmitState(.audio, duration: duration)
            transmitGain.set(dB: 0)
            let plan = TransmitPacer.Plan(samples: samples, sampleRate: transmitSampleRate,
                                          chunk: Self.txChunk, lead: Self.txLead, gain: transmitGain)
            let pacer = TransmitPacer(plan, send: { [weak self, transport] chunk, peak in
                transport.send(audio: chunk)
                Task { @MainActor [weak self] in self?.micLevelArrived(peak) }
            }, finished: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.transmitRequested, self.txSession == session else { return }
                    self.stopTransmit()
                }
            })
            self.pacer = pacer
            pacer.start()
            keyUp(session: session)
        }
    }

    /// Stops transmitting: the source stops, and the PTT goes off once the
    /// audio already sent has reached the radio.
    public func stopTransmit() {
        guard transmitRequested else { return }
        let generated = transmitSource == .audio
        stopSource()
        if generated {
            let hold = Self.txTail + Self.rxStreamDelay
            rxMutedUntil = clock() + hold
            after(hold + 0.01) { [weak self] in self?.applyVolume() }
        }
        endTransmitState()
        after(Self.txTail) { [weak self] in
            guard let self, !self.transmitRequested else { return }
            self.send(CIVCommand.setTransmit(false))
            self.after(0.3) { [weak self] in self?.send(CIVCommand.readTransmit()) }
        }
    }

    /// Transmits a sine tone, then unkeys: for the command-line tool's
    /// tests (fake radio, dummy load).
    public func transmitTone(frequency: Double, seconds: Double) {
        let rate = transmitSampleRate
        let samples = (0..<Int(seconds * rate)).map { i -> Int16 in
            Int16(12_000 * toneSine(2 * Double.pi * frequency * Double(i) / rate))
        }
        startTransmit(.audio(samples))
    }

    /// The app's side of starting: state, then observers. Returns the
    /// transmission's session number.
    private func beginTransmitState(_ kind: TransmitSource.Kind, duration: Double?) -> Int {
        txSession += 1
        transmitRequested = true
        transmitStartedAt = clock()
        transmitSource = kind
        transmitDuration = duration
        applyVolume()
        notify { $0.radioDidUpdateTransmit(self) }
        return txSession
    }

    /// PTT on, and the 3-minute limit.
    private func keyUp(session: Int) {
        send(CIVCommand.setTransmit(true))
        after(0.5) { [weak self] in self?.send(CIVCommand.readTransmit()) }
        after(Self.transmitLimit) { [weak self] in
            guard let self, self.transmitRequested, self.txSession == session else { return }
            self.stopTransmit()
            let reason = "Transmit time limit (3 minutes) reached"
            self.notify { $0.radio(self, transmitDidStop: reason) }
        }
    }

    #if canImport(AVFoundation)
    private func startMicrophone(session: Int) {
        guard let transport else { return endTransmitState() }
        let mic = input ?? AudioInput()
        input = mic
        mic.gain = Self.linearGain(dB: micGainDB)
        do {
            try mic.start(sampleRate: transmitSampleRate, chunk: Self.txChunk) { [weak self, transport] samples, peak in
                transport.send(audio: samples)
                Task { @MainActor [weak self] in self?.micLevelArrived(peak) }
            }
        } catch {
            endTransmitState()
            let reason = "Microphone: \(error)"
            notify { $0.radio(self, transmitDidStop: reason) }
            return
        }
        keyUp(session: session)
    }
    #endif

    /// CW has no audio input: a change to it ends the app's transmission.
    private func stopTransmitIfNoPhone() {
        guard transmitRequested, mode == .cw || mode == .cwr else { return }
        stopTransmit()
        let reason = "Transmit stopped: no audio in CW"
        notify { $0.radio(self, transmitDidStop: reason) }
    }

    private func micLevelArrived(_ peak: Float) {
        guard transmitRequested else { return }
        let t = clock()
        guard t - lastMicNotify >= 0.05 else { return }
        lastMicNotify = t
        notify { $0.radio(self, micLevel: peak) }
    }

    /// Stops whatever feeds the transmit audio.
    private func stopSource() {
        pacer?.stop()
        pacer = nil
        #if canImport(AVFoundation)
        input?.stop()
        #endif
    }

    /// Back to receive on the app's side (the PTT is handled by the caller).
    private func endTransmitState() {
        guard transmitRequested else { return }
        transmitRequested = false
        transmitStartedAt = nil
        transmitSource = nil
        transmitDuration = nil
        txSession += 1
        applyVolume()
        notify { $0.radioDidUpdateTransmit(self) }
        notify { $0.radio(self, micLevel: 0) }
    }

    private func readControls() {
        for f in RadioFunction.allCases { send(CIVCommand.readFunction(f)) }
        for l in RadioLevel.allCases { send(CIVCommand.readLevel(l)) }
        send(CIVCommand.readAttenuator())
        send(CIVCommand.readTransmit())
        if supportsNotch == true { send(CIVCommand.readNotch()) }
        if supportsAGC == true { send(CIVCommand.readAGC()) }
        if supportsATU == true { send(CIVCommand.readATU()) }
    }

    /// Like probeAGC, for 7E 06.
    private func probeATU() {
        guard let transport else { return }
        let id = ObjectIdentifier(transport)
        send(CIVCommand.readATU())
        after(Self.edgesProbeTimeout) { [weak self] in
            guard let self, let current = self.transport, ObjectIdentifier(current) == id,
                  self.supportsATU == nil else { return }
            self.supportsATU = false
            self.notify { $0.radioDidUpdateControls(self) }
        }
    }

    /// Like probeNotch, for 16 12.
    private func probeAGC() {
        guard let transport else { return }
        let id = ObjectIdentifier(transport)
        send(CIVCommand.readAGC())
        after(Self.edgesProbeTimeout) { [weak self] in
            guard let self, let current = self.transport, ObjectIdentifier(current) == id,
                  self.supportsAGC == nil else { return }
            self.supportsAGC = false
            self.notify { $0.radioDidUpdateControls(self) }
        }
    }

    /// Like probeFilterEdges, for 7E 02.
    private func probeNotch() {
        guard let transport else { return }
        let id = ObjectIdentifier(transport)
        send(CIVCommand.readNotch())
        after(Self.edgesProbeTimeout) { [weak self] in
            guard let self, let current = self.transport, ObjectIdentifier(current) == id,
                  self.supportsNotch == nil else { return }
            self.supportsNotch = false
        }
    }

    /// The firmware check: 7E 05 (see `hasFirmwareExtensions`). No answer
    /// in time (NG carries no command to match) means it is not there.
    private func probeFirmware() {
        guard let transport else { return }
        let id = ObjectIdentifier(transport)
        send(CIVCommand.readBusy())
        after(Self.edgesProbeTimeout) { [weak self] in
            guard let self, let current = self.transport, ObjectIdentifier(current) == id,
                  self.supportsBusy == nil else { return }
            self.supportsBusy = false
            self.firmwareChecked()
        }
    }

    /// The controls that depend on it are redrawn (TX, filter, notch, AGC).
    private func firmwareChecked() {
        notify { $0.radioDidCheckFirmware(self) }
        notify { $0.radioDidUpdateControls(self) }
        notify { $0.radioDidUpdateFilter(self) }
        notify { $0.radioDidUpdateTransmit(self) }
    }

    /// Like probeFilterEdges, for 7E 04.
    private func probeTXMeter() {
        guard let transport else { return }
        let id = ObjectIdentifier(transport)
        send(CIVCommand.readTXMeter())
        after(Self.edgesProbeTimeout) { [weak self] in
            guard let self, let current = self.transport, ObjectIdentifier(current) == id,
                  self.supportsTXMeter == nil else { return }
            self.supportsTXMeter = false
        }
    }

    /// Asks the radio for its mode (it can change it by itself, e.g. on a
    /// band change); the answer comes as `radioDidUpdateMode`.
    public func readMode() {
        guard state.isConnected else { return }
        send(CIVCommand.readSelectedMode())
    }

    /// Reads the four station fields (7E 03 00…03). Called at connection;
    /// call it again when the values are about to be used (opening a
    /// keyboard mode), since they can be changed on the radio meanwhile.
    /// Firmware without 7E 03 answers NG, which carries no command to
    /// match, so no complete answer in time means "not supported".
    public func readStation() {
        guard let transport, supportsStation != false else { return }
        stationRead += 1
        let read = stationRead
        let id = ObjectIdentifier(transport)
        stationFields = [:]
        for field in StationField.allCases { send(CIVCommand.readStation(field)) }
        after(Self.edgesProbeTimeout) { [weak self] in
            guard let self, let current = self.transport, ObjectIdentifier(current) == id,
                  self.stationRead == read, self.supportsStation == nil else { return }
            self.supportsStation = false
            self.notify { $0.radioDidUpdateStation(self) }
        }
    }

    // MARK: Events

    private func handle(_ event: TransportEvent) {
        switch event {
        case .state(let s):
            state = s
            switch s {
            case .connected:
                radioConnected()
                startAudio()
                startPolling()
            case .disconnected, .failed:
                if transmitRequested {
                    stopSource()
                    endTransmitState()
                }
                isTransmitting = false
                stopAudio()
                pollGeneration += 1
                transport = nil
            case .connecting:
                break   // keep the output running across a reconnection
            }
            notify { $0.radio(self, didChangeState: s) }
        case .civ(let bytes):
            for frame in parser.feed(bytes) { handle(frame) }
        }
    }

    private func radioConnected() {
        // 25 00 / 26 00 rather than 03 / 04: the firmware's LAN server
        // ignores CI-V frames without data bytes.
        send(CIVCommand.readSelectedFrequency())
        send(CIVCommand.readSelectedMode())
        send(CIVCommand.readFilterWidth())
        probeFilterEdges()
        probeNotch()
        probeAGC()
        probeATU()
        readStation()
        probeTXMeter()
        probeFirmware()
        readControls()
        send(CIVCommand.setScope(true))
        send(CIVCommand.setScopeDataOutput(true))
    }

    private func handle(_ frame: CIVFrame) {
        guard frame.from == CIVFrame.radioAddress,
              frame.to == CIVFrame.controllerAddress || frame.to == CIVFrame.broadcastAddress
        else { return }

        switch CIVEvent(frame: frame) {
        case .frequency(let hz):
            guard clock() >= ignoreFrequencyUntil, hz != frequency else { return }
            frequency = hz
            notify { $0.radioDidUpdateFrequency(self) }

        case .mode(let m):
            guard clock() >= ignoreModeUntil else { return }
            civMode = m
            // The mode notification does not carry the data flag: for
            // LSB/USB wait for the 1A 06 answer, so USB-D never shows as
            // USB for a moment.
            if OperatingMode(civMode: m, data: false)?.supportsDataFlag == true {
                send(CIVCommand.readSelectedMode())
            } else {
                updateMode()
            }

        case .dataMode(let on):
            guard clock() >= ignoreModeUntil else { return }
            dataFlag = on
            updateMode()

        case .modeAndData(let m, let on):
            guard clock() >= ignoreModeUntil else { return }
            civMode = m
            dataFlag = on
            updateMode()

        case .scope(let payload):
            if let f = scope.process(payload) {
                lastScope = f
                if let z = ScopeZoom.zoom(of: f), z != scopeZoom, clock() >= scopeZoomHoldUntil {
                    scopeZoom = z
                    notify { $0.radioDidUpdateControls(self) }
                }
                notify { $0.radio(self, didReceive: f) }
            }

        case .filterWidthCode(let code):
            // Answers to reads sent before a mode change from the app
            // describe the old mode's filter.
            guard clock() >= ignoreModeUntil else { return }
            filterCode = code
            updateFilter()

        case .filterEdges(let low, let high):
            supportsFilterEdges = true
            guard clock() >= ignoreModeUntil, clock() >= edgesHoldUntil, pendingEdges == nil else { return }
            exactEdges = FilterEdges(low: low, high: high)
            filterEdgesReadTime = clock()
            // CW: low = pitch - width/2 and high = low + width, unless low
            // was clipped at 0 (then the pitch cannot be told).
            if mode == .cw || mode == .cwr, low > 0, high > low {
                cwPitch = low + (high - low) / 2
            }
            updateFilter()

        case .cwPitch:
            break   // see cwPitch: 14 09 answers with the TX power

        case .function(let f, let on):
            guard clock() >= functionHoldUntil[f] ?? 0, functions[f] != on else { return }
            functions[f] = on
            notify { $0.radioDidUpdateControls(self) }

        case .level(let l, let value):
            let p = l.percent(civValue: value)
            guard clock() >= levelHoldUntil[l] ?? 0, pendingLevels[l] == nil, levels[l] != p else { return }
            levels[l] = p
            notify { $0.radioDidUpdateControls(self) }

        case .transmitting(let on):
            transmitStateRead(on)

        case .txMeter(let m):
            supportsTXMeter = true
            txMeter = m
            transmitStateRead(m.isTransmitting)
            notify { $0.radioDidUpdateTXMeter(self) }

        case .busy(let busy):
            if supportsBusy != true {
                supportsBusy = true
                firmwareChecked()
            }
            guard busy != isBusy else { return }
            isBusy = busy
            // The radio's app owns the radio now: the app's own
            // transmission stops at once (the observers do the rest).
            if busy, transmitRequested {
                stopTransmit()
                let reason = "Stopped: an app was opened on the radio"
                notify { $0.radio(self, transmitDidStop: reason) }
            }
            notify { $0.radioDidUpdateBusy(self) }

        case .agc(let a):
            let first = supportsAGC != true
            supportsAGC = true
            guard clock() >= agcHoldUntil, agc != a || first else { return }
            agc = a
            notify { $0.radioDidUpdateControls(self) }

        case .atu(let a):
            let first = supportsATU != true
            supportsATU = true
            guard clock() >= atuHoldUntil, atu != a || first else { return }
            atu = a
            notify { $0.radioDidUpdateControls(self) }

        case .attenuator(let on):
            guard clock() >= attenuatorHoldUntil, attenuator != on else { return }
            attenuator = on
            notify { $0.radioDidUpdateControls(self) }

        case .notch(let n):
            let first = supportsNotch != true
            supportsNotch = true
            guard clock() >= notchHoldUntil, pendingNotch == nil, notch != n || first else { return }
            notch = n
            notify { $0.radioDidUpdateControls(self) }

        case .sMeter(let value):
            sMeter = SMeter.dBm(fromCIV: value)
            notify { $0.radioDidUpdateMeter(self) }

        case .station(let field, let text):
            stationFields[field] = text
            guard stationFields.count == StationField.allCases.count else { return }
            var info = StationInfo()
            for (f, t) in stationFields { info[f] = t }
            stationFields = [:]
            supportsStation = true
            station = info
            notify { $0.radioDidUpdateStation(self) }

        case .ok, .ng, .other:
            break
        }
    }

    /// What the radio says about transmitting (1C 00 or 7E 04).
    private func transmitStateRead(_ on: Bool) {
        let was = isTransmitting
        isTransmitting = on
        // The radio dropped out of TX while the app was transmitting
        // (its 3 s audio watchdog, or refused): stop here too. Not in
        // the first moments, before the radio has switched over.
        if !on, transmitRequested, let start = transmitStartedAt, clock() - start > 1.5 {
            stopSource()
            endTransmitState()
            let reason = "The radio went back to receive"
            notify { $0.radio(self, transmitDidStop: reason) }
        }
        if was != on {
            notify { $0.radioDidUpdateTransmit(self) }
            // One more reading at the end of TX: the final SWR.
            if !on, supportsTXMeter == true { after(0.2) { [weak self] in self?.send(CIVCommand.readTXMeter()) } }
        }
    }

    private func updateMode() {
        guard let civMode, let m = OperatingMode(civMode: civMode, data: dataFlag), m != mode else { return }
        mode = m
        notify { $0.radioDidUpdateMode(self) }
        stopTransmitIfNoPhone()
        filterNeedsReading()
    }

    /// Every mode has its own filter, and the width code means something
    /// else in AM/FM: forget the old one (it would be drawn wrong) and
    /// read the new one.
    private func filterNeedsReading() {
        forgetFilter()
        readFilter()
    }

    private func forgetFilter() {
        exactEdges = nil
        filterEdgesReadTime = nil
        filterCode = nil
        filterWidth = nil
        if filterEdges != nil {
            filterEdges = nil
            notify { $0.radioDidUpdateFilter(self) }
        }
    }

    private func readFilter() {
        send(CIVCommand.readFilterWidth())
        if supportsFilterEdges == true { send(CIVCommand.readFilterEdges()) }
    }

    private func updateFilter() {
        guard let mode else { return }
        if let code = filterCode {
            filterWidth = FilterWidth.hertz(code: code, mode: mode)
        }
        let edges = exactEdges ?? FilterEdges.estimate(mode: mode, width: filterWidth, cwPitch: cwPitch)
        guard edges != filterEdges else { return }
        filterEdges = edges
        if let edges { audio.declipper.setBand(low: Double(edges.low), high: Double(edges.high)) }
        notify { $0.radioDidUpdateFilter(self) }
    }

    /// Asks for the exact filter edges. Firmware without 7E 01 answers NG,
    /// which carries no command to match, so no answer in time means "not
    /// supported" and the edges stay estimated.
    private func probeFilterEdges() {
        guard let transport else { return }
        let id = ObjectIdentifier(transport)
        send(CIVCommand.readFilterEdges())
        after(Self.edgesProbeTimeout) { [weak self] in
            guard let self, let current = self.transport, ObjectIdentifier(current) == id,
                  self.supportsFilterEdges == nil else { return }
            self.supportsFilterEdges = false
        }
    }

    private func startPolling() {
        pollGeneration += 1
        let generation = pollGeneration
        poll(every: Self.pollInterval, generation: generation) {
            $0.send(CIVCommand.readFilterWidth())
            if $0.supportsFilterEdges == true { $0.send(CIVCommand.readFilterEdges()) }
            $0.readControls()
            if $0.supportsBusy != false { $0.send(CIVCommand.readBusy()) }
            // Catches a TX keyed on the radio (microphone PTT) within a second.
            if $0.supportsTXMeter == true, !$0.isTransmitting { $0.send(CIVCommand.readTXMeter()) }
        }
        // In TX the transmit meters instead of the S-meter.
        poll(every: Self.meterInterval, generation: generation) {
            if ($0.transmitRequested || $0.isTransmitting), $0.supportsTXMeter == true {
                $0.send(CIVCommand.readTXMeter())
            } else {
                $0.send(CIVCommand.readSMeter())
            }
        }
    }

    /// Repeats `body` while connected and until the next (dis)connection.
    private func poll(every interval: Double, generation: Int, _ body: @escaping @MainActor (Radio) -> Void) {
        after(interval) { [weak self] in
            guard let self, self.pollGeneration == generation, self.state.isConnected else { return }
            body(self)
            self.poll(every: interval, generation: generation, body)
        }
    }

    // MARK: Audio

    private func startAudio() {
        #if canImport(AVFoundation)
        let out = output ?? AudioOutput(buffer: audio.buffer)
        output = out
        guard !out.isRunning else { return }
        do {
            try out.start()
            applyVolume()
        } catch {
            let message = "\(error)"
            notify { $0.radio(self, audioDidFail: message) }
        }
        #endif
    }

    /// Starts the receive audio again if it stopped while connected: on the
    /// iPad, after the audio session was interrupted (a call, Siri).
    public func resumeAudio() {
        guard state.isConnected else { return }
        startAudio()
    }

    private func stopAudio() {
        #if canImport(AVFoundation)
        output?.stop()
        #endif
    }

    private func applyVolume() {
        #if canImport(AVFoundation)
        // Receive audio is silent while the app transmits.
        let holding = clock() < rxMutedUntil         // the tail of a generated TX
        output?.volume = isMuted || transmitRequested || holding ? 0 : volume
        #endif
    }

    // MARK: Helpers

    private func flushFrequency() {
        guard let hz = pendingFrequency, state.isConnected else { return }
        let elapsed = clock() - lastFrequencySend
        if elapsed < Self.tuneInterval {
            if !tuneFlushScheduled {
                tuneFlushScheduled = true
                after(Self.tuneInterval - elapsed) { [weak self] in
                    self?.tuneFlushScheduled = false
                    self?.flushFrequency()
                }
            }
            return
        }
        pendingFrequency = nil
        lastFrequencySend = clock()
        send(CIVCommand.setFrequency(hz))
        // After the last step, ask where the radio really is.
        after(Self.echoWindow + 0.05) { [weak self] in
            guard let self, self.clock() >= self.ignoreFrequencyUntil else { return }
            self.send(CIVCommand.readSelectedFrequency())
        }
    }

    private func send(_ frame: CIVFrame) {
        transport?.send(civ: frame.bytes)
    }

    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { work() }
        }
    }

    private func clock() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1e9
    }
}

#if canImport(Darwin)
import Darwin
private func toneSine(_ x: Double) -> Double { Darwin.sin(x) }
private func toneExp(_ x: Double) -> Double { Darwin.exp(x) }
#elseif canImport(Glibc)
import Glibc
private func toneSine(_ x: Double) -> Double { Glibc.sin(x) }
private func toneExp(_ x: Double) -> Double { Glibc.exp(x) }
#endif
