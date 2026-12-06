import Foundation
import X6100Kit

/// "Scan Broadcast" without its views, for the iPad (the Mac has its own
/// copy in BroadcastBarViewController for now): AM with a 5 kHz filter,
/// then the next broadcast station up (the 1KO125 firmware's broadcast scan
/// on the scope frames, X6100Kit BroadcastScan); pressed again while it
/// measures: stop. The options are BroadcastScanOptions (saved).
///
/// Works only while `isActive` (PHONE shown): leaving PHONE stops it.
///
/// The speaker is silent while the scan moves (it measures on the scope
/// frames, not on the audio) and back when it stops, on a station or not;
/// only the playback, the saved mute (AppModel.isMuted) does not change.
@MainActor
public final class BroadcastScanner: RadioObserver {
    public static let amFilter = FilterEdges(low: 0, high: 5000)

    /// The scan started or stopped (to show it).
    public var onState: (() -> Void)?
    public var isRunning: Bool { scan.isRunning }

    /// PHONE is shown: only then the scan acts on the radio.
    public var isActive = false {
        didSet { if !isActive { stop() } }
    }

    private var radio: Radio { AppModel.shared.radio }
    private let scan = BroadcastScan()
    private var timer: Timer?
    private var wantAMFilter = false
    /// The radio gives each band its own mode: on a band change it goes
    /// back to the band's, so AM is set again after the frequency, and
    /// kept for a while after the scan's last move.
    private var holdAMUntil = 0.0

    public init() {
        scan.tune = { [weak self] hz in self?.tune(hz) }
        scan.stateChanged = { [weak self] in self?.stateChanged() }
        scan.scheduleFrequencies = { lo, hi, onAir in
            ChannelLibrary.shared.schedule?.frequencies(from: lo, to: hi, onAirNow: onAir) ?? []
        }
        scan.describe = { hz in ChannelLibrary.shared.stations(at: hz).first?.name ?? "" }
        BroadcastScanOptions.saved.apply(to: scan)
        radio.addObserver(self)
    }

    // MARK: Options

    public var options: BroadcastScanOptions { BroadcastScanOptions.saved }

    public func setOptions(_ o: BroadcastScanOptions) {
        BroadcastScanOptions.saved = o
        o.apply(to: scan)
    }

    // MARK: Scan

    /// The button: the next station up (AM, 5 kHz first); while it
    /// measures, stop.
    public func press() {
        guard isActive, radio.state.isConnected, let f = radio.frequency else { return }
        if !scan.isRunning {
            if radio.mode != .am {
                radio.setMode(.am)
                wantAMFilter = true
            } else if radio.filterEdges.map({ $0.high != Self.amFilter.high }) ?? true {
                wantAMFilter = true
            }
        }
        scan.next(now: Date().timeIntervalSince1970, dial: f)
        holdAMUntil = Date().timeIntervalSince1970 + 3
        startTimer()
        applyAMFilter()
    }

    public func stop() {
        if scan.isRunning { scan.stop(nil) }
        muteWhileScanning()
        holdAMUntil = 0
        wantAMFilter = false
        stopTimer()
    }

    private func tune(_ hz: Int) {
        radio.setFrequency(hz)
        holdAMUntil = Date().timeIntervalSince1970 + 3
        keepAM()
    }

    private func keepAM() {
        guard isActive, Date().timeIntervalSince1970 < holdAMUntil || scan.isRunning, radio.mode != .am else { return }
        radio.setMode(.am)
        wantAMFilter = true
        startTimer()
    }

    /// 5 kHz once the radio is in AM (each mode has its own filter), after
    /// a short wait so the radio has really changed mode.
    private func applyAMFilter() {
        guard isActive, wantAMFilter, radio.mode == .am, radio.canSetFilter else { return }
        wantAMFilter = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isActive, self.radio.mode == .am, self.radio.canSetFilter else { return }
                self.radio.setFilterEdges(Self.amFilter)
            }
        }
    }

    private func stateChanged() {
        if scan.isRunning { startTimer() } else if !wantAMFilter { stopTimer() }
        muteWhileScanning()
        onState?()
    }

    /// The scan muted the speaker (and will give it back).
    private var mutedByScan = false

    private func muteWhileScanning() {
        if scan.isRunning {
            guard !mutedByScan else { return }
            mutedByScan = true
            radio.isMuted = true
        } else if mutedByScan {
            mutedByScan = false
            radio.isMuted = AppModel.shared.isMuted     // as the user left it
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        keepAM()
        applyAMFilter()
        scan.tick(now: Date().timeIntervalSince1970, dial: radio.frequency ?? 0)
        if !scan.isRunning && !wantAMFilter && Date().timeIntervalSince1970 >= holdAMUntil { stopTimer() }
    }

    // MARK: RadioObserver

    public func radio(_ radio: Radio, didChangeState state: TransportState) {
        if !state.isConnected { stop() }
        onState?()
    }

    public func radioDidUpdateMode(_ radio: Radio) {
        keepAM()
        applyAMFilter()
    }

    public func radio(_ radio: Radio, didReceive scope: ScopeFrame) {
        scan.frame(scope)
    }
}
