import Dispatch

/// Each app sets the radio up its own way when it opens: mode, filter and,
/// for the digital apps, the DSP off (NR, NB, notch). Nothing is
/// remembered and nothing is put back: the next app (PHONE included) sets
/// its own. Decided with the user on 2026-11-30, after the version that
/// saved and restored the user's state proved confusing.
///
/// - Digital apps keep their mode while open (the radio changes mode by
///   itself on a band change: the app's comes back) and the DSP off.
/// - The filter is set once the radio is in the app's mode and has read
///   its filter, then checked against what the radio reads back and set
///   again (up to `maxFilterAttempts`, waiting longer each time) until it
///   is right; again after any mode change. If it never is,
///   `onFilterFailed` is called.
/// - PHONE (`enterPhone`), only when coming from another app: on an amateur
///   or CB band LSB (below 10 MHz, but 60 m) or USB, 100–3000 Hz;
///   elsewhere AM, 0–5000 Hz (2026-12-08; 0–3000 before). Then the user's. The same on a
///   band PHONE goes to for the first time (`enterPhoneBand`, BandMemory).
///
/// The filter needs 1KO125 (7E 01): without it the filter is left alone.
@MainActor
public final class RadioSettingsSession {
    public enum ModeRule: Equatable, Sendable {
        /// This mode (the others accepted too: CW-R in CW).
        case fixed(OperatingMode, alsoAccepted: Set<OperatingMode> = [])
        /// A data mode on the sideband of the frequency the radio is on:
        /// LSB-D below 10 MHz (but 60 m), USB-D above (SSTV, 2026-12-08).
        /// Checked again when the frequency changes.
        case dataBySideband
    }

    public enum FilterRule: Equatable, Sendable {
        case edges(FilterEdges)
        /// CW: this width, centred on the pitch (the radio keeps it there).
        case cwWidth(Int)
    }

    public struct Profile: Equatable, Sendable {
        public var mode: ModeRule
        public var filter: FilterRule?
        /// NR, NB and notch off, and kept off while the app is open.
        public var dspOff: Bool
        /// Mode and filter kept while the app is open; false: set once.
        public var keeps: Bool

        public init(mode: ModeRule, filter: FilterRule?, dspOff: Bool, keeps: Bool = true) {
            self.mode = mode
            self.filter = filter
            self.dspOff = dspOff
            self.keeps = keeps
        }

        /// The digital apps: a data mode, a filter, the DSP off.
        public static func digital(_ mode: OperatingMode, filter: FilterEdges?) -> Profile {
            Profile(mode: .fixed(mode), filter: filter.map { .edges($0) }, dspOff: true)
        }

        /// SSTV: LSB-D on 80 and 40 m, USB-D from 20 m up (as the band's
        /// voice sideband), 1000–2500 Hz, DSP off.
        public static let sstv = Profile(mode: .dataBySideband, filter: .edges(FilterEdges(low: 1000, high: 2500)),
                                         dspOff: true)
        /// CW: CW (CW-R stays), 500 Hz on the pitch, DSP off as in the
        /// digital apps (2026-12-09: it spoils the decoding).
        public static let cw = Profile(mode: .fixed(.cw, alsoAccepted: [.cwr]), filter: .cwWidth(500), dspOff: true)

        /// PHONE's filters: SSB up to 3000 Hz, AM up to 5000 Hz (broadcast).
        public static let phoneSSBFilter = FilterEdges(low: 100, high: 3000)
        public static let phoneAMFilter = FilterEdges(low: 0, high: 5000)

        /// PHONE on `hz`: set once, the DSP the user's. Amateur and CB
        /// bands: the sideband, 100–3000 Hz; elsewhere AM, 0–5000 Hz.
        public static func phone(at hz: Int) -> Profile {
            switch Bands.kind(of: hz) {
            case .amateur, .cb:
                return Profile(mode: .fixed(Bands.sideband(at: hz)), filter: .edges(phoneSSBFilter),
                               dspOff: false, keeps: false)
            case .broadcast, .other:
                return Profile(mode: .fixed(.am), filter: .edges(phoneAMFilter),
                               dspOff: false, keeps: false)
            }
        }
    }

    /// Amateur, CB and broadcast bands, for PHONE and the sideband.
    public enum Bands {
        public enum Kind: Equatable, Sendable { case amateur, cb, broadcast, other }

        /// IARU Region 1 (kHz).
        public static let amateur: [ClosedRange<Int>] = [
            1810...2000, 3500...3800, 5351...5367, 7000...7200, 10100...10150, 14000...14350,
            18068...18168, 21000...21450, 24890...24990, 28000...29700, 50000...54000,
        ]
        /// CB, channel 1 to 40, and the freeband above it (kHz), as the band
        /// menu (QuickBand.cb).
        public static let cb: [ClosedRange<Int>] = [26965...27905]
        /// LW, MW and the short wave broadcast bands (kHz).
        public static let broadcast: [ClosedRange<Int>] = [
            148...284, 526...1710, 2300...2495, 3200...3400, 3900...4000, 4750...5060, 5900...6200,
            7200...7450, 9400...9900, 11600...12100, 13570...13870, 15100...15800, 17480...17900,
            18900...19020, 21450...21850, 25670...26100,
        ]

        public static func kind(of hz: Int) -> Kind {
            let khz = hz / 1000
            if amateur.contains(where: { $0.contains(khz) }) { return .amateur }
            if cb.contains(where: { $0.contains(khz) }) { return .cb }
            if broadcast.contains(where: { $0.contains(khz) }) { return .broadcast }
            return .other
        }

        /// LSB below 10 MHz but on 60 m (USB by the rules there), USB above.
        public static func sideband(at hz: Int) -> OperatingMode {
            hz < 10_000_000 && !(5_250_000...5_450_000).contains(hz) ? .lsb : .usb
        }
    }

    private let radio: Radio
    /// The app open now.
    private var profile: Profile?
    /// An app other than PHONE was opened since PHONE last set the radio.
    private var cameFromApp = false
    private var generation = 0
    private var frequencyChanges = 0
    private var keepPending = false

    // The filter keeper.
    private var timer: DispatchSourceTimer?
    private var filterOK = false
    private var filterAttempts = 0
    private var nextFilterAttempt = 0.0
    /// The filter is checked only with a read taken after this (a mode
    /// change, a write: the radio needs a moment).
    private var settledAfter = 0.0
    private var startedAt = 0.0
    private var filterFailureReported = false
    private var lastDSPHold = 0.0

    public static let maxFilterAttempts = 6
    /// PHONE's mode and filter are checked this long at most.
    public static let setOnceTime = 10.0
    /// Time `exit` needs before the connection may close (nothing to put
    /// back).
    public static let exitTime = 0.0

    /// The filter could not be set (the wanted one); the app may tell the user.
    public var onFilterFailed: ((FilterEdges) -> Void)?

    public init(radio: Radio) {
        self.radio = radio
    }

    /// An app is open.
    public var isActive: Bool { profile != nil }

    /// The digital apps: `mode`, `filter` (nil: the radio's), DSP off.
    public func enter(mode: OperatingMode, filter: FilterEdges?) {
        enter(.digital(mode, filter: filter))
    }

    /// An app opens: the radio is set up for it.
    public func enter(_ new: Profile) {
        guard radio.state.isConnected else { return }
        generation += 1
        profile = new
        cameFromApp = cameFromApp || new.keeps
        radio.addObserver(self)
        if new.dspOff { holdDSPOff() }
        if let m = wantedMode(), !accepts(radio.mode) { radio.setMode(m) }
        restartFilter()
        startedAt = Radio.now()
        startTimer()
    }

    /// PHONE opens: its rule if coming from another app (not at connection,
    /// nor if PHONE was already there).
    public func enterPhone() {
        let apply = cameFromApp
        cameFromApp = false
        stop()
        guard apply, radio.state.isConnected, let f = radio.frequency else { return }
        enter(.phone(at: f))
    }

    /// PHONE goes to a band it has no memory of (BandMemory: the first time
    /// there): the rule of `enterPhone` for the frequency the radio is on,
    /// now. Not while another app keeps its own mode.
    public func enterPhoneBand() {
        guard profile?.keeps != true, radio.state.isConnected, let f = radio.frequency else { return }
        enter(.phone(at: f))
    }

    /// The app changed what it needs (e.g. another RTTY shift).
    public func setFilter(_ filter: FilterEdges) {
        guard var p = profile, p.filter != .edges(filter) else { return }
        p.filter = .edges(filter)
        profile = p
        restartFilter()
    }

    /// The user set the filter by hand (the filter panel): PHONE's set-once
    /// is over, the filter is theirs (no more checks, no "Filter not set"
    /// for a filter the radio did take). The digital apps keep theirs:
    /// nothing changes there (their filter is not editable anyway).
    public func userSetFilter() {
        guard let p = profile, !p.keeps else { return }
        stop()
    }

    /// The app is closing: the radio stays as it is, the next app sets its own.
    public func exit() { stop() }

    /// The same as exit (an app opened on the radio decides).
    public func abandon() { stop() }

    private func stop() {
        guard profile != nil else { return }
        radio.removeObserver(self)
        stopTimer()
        profile = nil
        generation += 1
    }

    // MARK: Mode

    /// The mode the app wants.
    private func wantedMode() -> OperatingMode? {
        switch profile?.mode {
        case .fixed(let m, _): return m
        case .dataBySideband:
            guard let f = radio.frequency else { return nil }
            return Bands.sideband(at: f) == .lsb ? .lsbData : .usbData
        case nil: return nil
        }
    }

    private func accepts(_ m: OperatingMode?) -> Bool {
        guard let m else { return false }
        switch profile?.mode {
        case .fixed(let mode, let also): return m == mode || also.contains(m)
        case .dataBySideband: return m == wantedMode()
        case nil: return false
        }
    }

    /// The radio left the app's mode (a band change brings the band's own
    /// mode): set it back. Not from inside the mode notification but just
    /// after it, once: if another observer set the mode in the same
    /// notification (the PHONE broadcast strip keeping AM did, 2026-11-30),
    /// the two would call each other without end.
    private func keepMode() {
        guard let p = profile, p.keeps, !accepts(radio.mode), !keepPending else { return }
        keepPending = true
        let g = generation
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.keepPending = false
                guard g == self.generation, self.profile != nil, !self.accepts(self.radio.mode),
                      let m = self.wantedMode() else { return }
                self.radio.setMode(m)
            }
        }
    }

    // MARK: DSP

    private func holdDSPOff() {
        lastDSPHold = Radio.now()
        if radio.functions[.noiseReduction] == true { radio.setFunction(.noiseReduction, on: false) }
        if radio.functions[.noiseBlanker] == true { radio.setFunction(.noiseBlanker, on: false) }
        if var n = radio.notch, n.isOn || n.isAuto {
            n.isOn = false
            n.isAuto = false
            radio.setNotch(n)
        }
    }

    /// NR, NB or the notch turned on (on the radio) while the app is open:
    /// off again, as the firmware keeps them with SSTV open.
    private func holdDSPOffIfChanged() {
        let on = radio.functions[.noiseReduction] == true || radio.functions[.noiseBlanker] == true
            || (radio.notch.map { $0.isOn || $0.isAuto } ?? false)
        guard on, Radio.now() - lastDSPHold > 1.5 else { return }
        holdDSPOff()
    }

    // MARK: Filter

    /// The filter has to be (checked) again: another filter or mode.
    private func restartFilter() {
        filterOK = false
        filterAttempts = 0
        nextFilterAttempt = 0
        filterFailureReported = false
        settledAfter = Radio.now() + 0.5
    }

    private var isCWFilter: Bool {
        if case .cwWidth = profile?.filter { return true }
        return false
    }

    /// The edges to write now (CW: around the pitch).
    private func wantedEdges() -> FilterEdges? {
        switch profile?.filter {
        case .edges(let e): return e
        case .cwWidth(let w):
            let low = max(0, (radio.cwPitch ?? 600) - w / 2)
            return FilterEdges(low: low, high: low + w)
        case nil: return nil
        }
    }

    /// Every 0.25 s while an app is open, until the filter is right: a
    /// read taken after the radio settled in the app's mode tells; if it
    /// is not the app's filter, it is set (again).
    private func checkFilter() {
        guard profile != nil, let wanted = wantedEdges(), !filterOK,
              radio.canSetFilter, accepts(radio.mode),
              let read = radio.filterEdgesReadTime, read >= settledAfter,
              let e = radio.filterEdges, e.isExact else { return }
        if Self.same(e, wanted, cw: isCWFilter) {
            filterOK = true
            return
        }
        let now = Radio.now()
        guard now >= nextFilterAttempt else { return }
        guard filterAttempts < Self.maxFilterAttempts else {
            if !filterFailureReported {
                filterFailureReported = true
                onFilterFailed?(wanted)
            }
            return
        }
        filterAttempts += 1
        radio.setFilterEdges(wanted)
        // The answer to the write's read-back comes about 0.9 s later;
        // then each attempt waits longer.
        settledAfter = now + 0.3
        nextFilterAttempt = now + min(1.2 * Double(1 << (filterAttempts - 1)), 5)
    }

    /// Edges the same within the radio's rounding; CW: the width (the radio
    /// centres it on the pitch).
    private static func same(_ a: FilterEdges, _ b: FilterEdges, cw: Bool) -> Bool {
        if cw { return abs(a.width - b.width) <= 10 }
        return abs(a.low - b.low) <= 10 && abs(a.high - b.high) <= 10
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        guard let p = profile else { return }
        if !p.keeps {
            // Set once (PHONE): done once the filter is right, or after a
            // while; then mode and filter are the user's.
            if filterOK || p.filter == nil || Radio.now() - startedAt > Self.setOnceTime {
                if !filterOK, p.filter != nil, radio.canSetFilter, let w = wantedEdges(), !filterFailureReported {
                    filterFailureReported = true
                    onFilterFailed?(w)
                }
                stop()
                return
            }
        }
        checkFilter()
        if p.dspOff { holdDSPOffIfChanged() }
    }

    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { work() }
        }
    }
}

extension RadioSettingsSession: RadioObserver {
    public func radioDidUpdateMode(_ radio: Radio) {
        guard profile != nil else { return }
        restartFilter()
        keepMode()
    }

    /// A new frequency may have brought another mode: ask for it once the
    /// radio has settled.
    public func radioDidUpdateFrequency(_ radio: Radio) {
        guard let p = profile, p.keeps else { return }
        frequencyChanges += 1
        let g = generation, change = frequencyChanges
        after(0.6) { [weak self] in
            // Only after the last of a series of changes (tuning steps).
            guard let self, g == self.generation, change == self.frequencyChanges, self.profile != nil else { return }
            self.radio.readMode()
            // SSTV: the sideband may change with the frequency even if the
            // radio's mode did not.
            if case .dataBySideband = self.profile?.mode { self.keepMode() }
        }
    }
}
