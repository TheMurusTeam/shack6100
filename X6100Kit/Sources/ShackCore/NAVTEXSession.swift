import Foundation
import X6100Kit

/// The NAVTEX app without its views (listening only), for the iPad (the
/// Mac's NAVTEXContextViewController still has its own copy): the decoder
/// (the 1KO125 firmware's, X6100Kit NAVTEXLib), the bulletins (assembled,
/// stored one file each, the radio's format), the plain SITOR-B text, the
/// frequency list and the scan as on the radio.
///
/// While it runs the radio is in USB-D with DSP off and a 400–1600 Hz
/// filter, the dial 1 kHz below the channel (tones at 915 and 1085 Hz,
/// marked on the spectrum), scope zoom 4×. The dial stays free (a change by
/// hand stops the scan). `stop()` puts everything back.
@MainActor
public final class NAVTEXSession: RadioObserver {
    public static let radioMode = OperatingMode.usbData
    public static let scopeZoom = 4
    /// As DSC: the same tones and keying.
    public static let filter = FilterEdges(low: 400, high: 1600)
    /// Plain text kept (characters); the oldest part goes beyond it.
    public static let rawMax = 64 * 1024

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// Plain text received (characters as they come).
    public var onText: ((String) -> Void)?
    /// A bulletin was stored (new or improved by another copy).
    public var onBulletin: ((NAVTEXStore.Item) -> Void)?
    /// A short message to show (scan, bulletins).
    public var onMessage: ((String) -> Void)?
    /// The scan started or stopped.
    public var onScanState: (() -> Void)?
    /// A bulletin is being received, or not any more.
    public var onReceiving: ((Bool) -> Void)?
    /// The radio's frequency changed (the channel shown).
    public var onChannel: (() -> Void)?

    public let store: NAVTEXStore
    /// The plain text, kept while another app is shown, until quitting.
    public private(set) var rawText = NAVTEXSession.savedRaw
    private static var savedRaw = ""
    private static var scanResume = false

    private let assembler = NAVTEXAssembler()
    private let scanner = NAVTEXScan()
    private var receiver: NAVTEXReceiver?
    private var zoomBefore: Int?
    private var timer: Timer?
    private var lastTick = 0.0
    private var running = false
    private var receiving = false

    private enum Key {
        static let channel = "NAVTEXChannel"
        static let wait = "NAVTEXScanWait"
    }

    /// `folder`: where the bulletins are kept (one file each).
    public init(folder: URL) {
        store = NAVTEXStore(folder: folder)
    }

    // MARK: Start and stop

    public func start() {
        guard !running else { return }
        running = true
        assembler.onBulletin = { [weak self] b in self?.received(b) }
        scanner.waitIndex = min(max(UserDefaults.standard.object(forKey: Key.wait) as? Int ?? 1, 0), NAVTEXScan.waits.count - 1)
        scanner.resume = Self.scanResume
        scanner.tune = { [weak self] hz in self?.tune(hz) }
        scanner.startMeasure = { [weak self] in self?.receiver?.startToneMeasure() }
        scanner.endMeasure = { [weak self] in self?.receiver?.endToneMeasure() }
        scanner.message = { [weak self] m in self?.onMessage?(m) }
        scanner.stateChanged = { [weak self] in
            guard let self else { return }
            Self.scanResume = self.scanner.resume
            self.onScanState?()
        }

        let ref = WeakRef(self)
        let receiver = NAVTEXReceiver { e in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ref.value?.handle(e) }
            }
        }
        self.receiver = receiver
        radio.audio.setSink { samples in receiver.process(samples) }
        radio.addObserver(self)

        model.session.enter(mode: Self.radioMode, filter: Self.filter)
        zoomBefore = radio.scopeZoom
        radio.setScopeZoom(Self.scopeZoom)
        // The last channel used, unless the radio is already on one of the list.
        let saved = UserDefaults.standard.integer(forKey: Key.channel)
        if currentChannel == nil, NAVTEXFrequencies.scanOrder.contains(saved) { tune(saved) }
        updateMarkers()

        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func stop() {
        guard running else { return }
        running = false
        timer?.invalidate()
        timer = nil
        scanner.stop(nil)
        Self.scanResume = scanner.resume
        radio.audio.setSink(nil)
        radio.removeObserver(self)
        assembler.flush()
        Self.savedRaw = rawText
        model.scopeMarkers = []
        if let z = zoomBefore, z != Self.scopeZoom { radio.setScopeZoom(z) }
        model.session.exit()
    }

    // MARK: Decoder

    private func handle(_ e: NAVTEXEvent) {
        guard running else { return }
        scanner.received(e)
        assembler.feed(e)
        if case .character(let c, _) = e, c != 13 {
            appendRaw(String(decoding: [c], as: UTF8.self))
        }
        updateReceiving()
    }

    private func tick() {
        guard running else { return }
        let now = Date().timeIntervalSince1970
        scanner.tick(now: now, dial: radio.frequency ?? 0)
        if now - lastTick >= 1 {
            lastTick = now
            assembler.tick()
            updateReceiving()
        }
    }

    private func updateReceiving() {
        let r = assembler.isActive
        guard r != receiving else { return }
        receiving = r
        onReceiving?(r)
    }

    public var isReceiving: Bool { receiving }

    private func received(_ b: NAVTEXBulletin) {
        let item = store.add(b)
        onBulletin?(item)
        onMessage?(b.isSITOR ? "SITOR-B message" : "NAVTEX \(b.code) – \(b.subject.isEmpty ? "start lost" : b.subject)")
    }

    // MARK: Plain text

    private func appendRaw(_ s: String) {
        rawText += s
        if rawText.utf8.count > Self.rawMax {
            // The oldest lines go: cut at a line end.
            let cut = rawText.index(rawText.startIndex, offsetBy: rawText.count - Self.rawMax * 3 / 4)
            if let nl = rawText[cut...].firstIndex(of: "\n") {
                rawText = String(rawText[rawText.index(after: nl)...])
            } else {
                rawText = String(rawText[cut...])
            }
        }
        onText?(s)
    }

    public func clearText() {
        rawText = ""
        Self.savedRaw = ""
    }

    // MARK: Frequency

    /// The channel of the list the radio is on now (dial + 1 kHz).
    public var currentChannel: Int? {
        guard let f = radio.frequency else { return nil }
        let ch = f + Int(NAVTEX.audioCentre)
        return NAVTEXFrequencies.scanOrder.contains(ch) ? ch : nil
    }

    /// A frequency chosen by hand: the scan stops.
    public func choose(_ hz: Int) {
        guard hz > 0 else { return }
        scanner.stop(nil)
        tune(hz)
        scanner.resume = false
        Self.scanResume = false
    }

    /// Dial 1 kHz below the channel; a new decoder, what was being
    /// received is closed.
    private func tune(_ hz: Int) {
        assembler.flush()
        receiver?.reset()
        UserDefaults.standard.set(hz, forKey: Key.channel)
        let dial = NAVTEX.dialHz(channel: hz)
        if radio.frequency != dial { radio.setFrequency(dial) }
        if radio.mode != Self.radioMode { radio.setMode(Self.radioMode) }
        updateMarkers()
        onChannel?()
    }

    private func updateMarkers() {
        guard let dial = radio.frequency else { return }
        let half = Int(NAVTEX.shift / 2), c = dial + Int(NAVTEX.audioCentre)
        model.scopeMarkers = [c - half, c + half]
    }

    // MARK: Scan

    public var isScanning: Bool { scanner.isRunning }

    public var waitIndex: Int {
        get { scanner.waitIndex }
        set {
            scanner.waitIndex = newValue
            UserDefaults.standard.set(newValue, forKey: Key.wait)
        }
    }

    /// Starts the scan (on from where it stopped, or from the lowest), or
    /// stops it.
    public func toggleScan(fromLowest: Bool = false) {
        if scanner.isRunning && !fromLowest {
            scanner.stop("Scan stopped")
            return
        }
        scanner.stop(nil)
        scanner.start(now: Date().timeIntervalSince1970, fromLowest: fromLowest)
        onScanState?()
    }

    // MARK: RadioObserver

    public func radioDidUpdateFrequency(_ radio: Radio) {
        guard running else { return }
        updateMarkers()
        onChannel?()
    }
}
