import Foundation
import X6100Kit

/// The SSTV app without its views, for the iPad (the Mac's
/// SSTVContextViewController still has its own copy). Receive as the
/// radio's SSTV app of the 1KO125 firmware, with its decoder (X6100Kit
/// SSTVLib): Auto RX, Manual RX, the split (a new VIS over a picture coming
/// in: OLD and NEW), Halt, Discard Old / New, denoise, garbage; received
/// pictures saved by themselves (SSTVStorage). Transmit a picture drawn by
/// the views (`transmit(rgb:)`) with its encoder; while transmitting the
/// receiver gets no audio; the level follows the ALC both ways, as in FT8.
///
/// While it runs the radio is in USB-D with a 1000–2500 Hz filter and DSP
/// off; the sync (1200 Hz) and white (2300 Hz) tones are marked on the
/// spectrum. `stop()` puts everything back.
@MainActor
public final class SSTVSession: RadioObserver {
    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// The RX canvas changed: another picture, rows, the split.
    public var onCanvas: (() -> Void)?
    /// A message to show over the RX canvas; seconds nil: until the next.
    public var onMessage: ((String, Double?) -> Void)?
    /// Auto/Manual RX started or stopped, a picture started or ended.
    public var onRXState: (() -> Void)?
    /// Transmitting started or ended.
    public var onTransmit: (() -> Void)?
    /// While sending: how far down the picture is on the air (0…1); nil
    /// when not sending.
    public var onSendProgress: ((Double?) -> Void)?
    /// A received picture saved (not garbage): the file shown (NAME_dn.png
    /// when denoised by ML).
    public var onPictureSaved: ((URL) -> Void)?

    /// The picture on the RX canvas (NEW in a split).
    public private(set) var picture: SSTVPicture?
    /// OLD in a split.
    public private(set) var oldPicture: SSTVPicture?

    private var receiver: SSTVReceiver?
    private var pictures: [Int: SSTVPicture] = [:]
    private var currentID: Int?
    private var oldID: Int?
    /// Pictures dropped with Discard Old / New: not saved, even when their
    /// decode was already running.
    private var discardedIDs: Set<Int> = []
    private var observers: [NSObjectProtocol] = []
    private var running = false

    /// The last picture, shown again when coming back to the app.
    private static var lastPicture: SSTVPicture?

    private enum Key {
        static let denoise = "SSTVDenoise"            // Bool, before ML: Off / Classic
        static let denoiseMode = "SSTVDenoiseMode"
        static let discardGarbage = "SSTVDiscardGarbage"
        static let manualMode = "SSTVManualMode"
        static let txMode = "SSTVTXMode"
        static let rst = "SSTVRST"
    }

    public init() {}

    // MARK: Start and stop

    public func start() {
        guard !running else { return }
        running = true
        if let p = Self.lastPicture {
            pictures[p.id] = p
            picture = p
        }
        let ref = WeakRef(self)
        let receiver = SSTVReceiver { event in
            // Saved even if the app is gone (Stop decodes what came in).
            if case .finished(let id, let image?) = event {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // Not a picture dropped with Discard Old / New.
                        if ref.value?.discardedIDs.contains(id) ?? false { return }
                        #if canImport(ImageIO)
                        SSTVStorage.save(image) { name in
                            MainActor.assumeIsolated { ref.value?.saved(name, garbage: image.isGarbage, id: id) }
                        }
                        #endif
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ref.value?.handle(event) }
            }
        }
        if SSTVNeuralDenoiser.modelURL == nil {
            SSTVNeuralDenoiser.modelURL = Bundle.main.url(forResource: "sstv_dnn", withExtension: "bin")
        }
        receiver.denoise = denoise
        receiver.discardGarbage = discardGarbage
        self.receiver = receiver
        // LSB-D on 80 and 40 m, USB-D above, 1000–2500 Hz, NR, NB and notch off.
        model.session.enter(.sstv)
        let gate = rxGate
        radio.audio.setSink { samples in
            if gate.paused { return }
            receiver.process(samples)
        }
        radio.addObserver(self)
        updateMarkers()
        onCanvas?()
        onRXState?()
    }

    public func stop() {
        guard running else { return }
        running = false
        model.session.exit()
        radio.audio.setSink(nil)
        if sending { radio.stopTransmit() }
        sendTimer?.invalidate()
        sendTimer = nil
        receiver?.stop()
        radio.removeObserver(self)
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        if let id = currentID ?? Self.lastPicture?.id, let p = pictures[id] { Self.lastPicture = p }
        model.scopeMarkers = []
    }

    // MARK: RX settings

    /// The radio's Denoise: Off, Classic (the default), ML.
    public var denoise: SSTVDenoise {
        get {
            let d = UserDefaults.standard
            if let v = d.object(forKey: Key.denoiseMode) as? Int, let m = SSTVDenoise(rawValue: v) { return m }
            return d.object(forKey: Key.denoise) as? Bool == false ? .off : .classic
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.denoiseMode)
            receiver?.denoise = newValue
        }
    }

    /// Off by default, as on the radio.
    public var discardGarbage: Bool {
        get { UserDefaults.standard.bool(forKey: Key.discardGarbage) }
        set {
            UserDefaults.standard.set(newValue, forKey: Key.discardGarbage)
            receiver?.discardGarbage = newValue
        }
    }

    /// Manual RX: an index of SSTVMode.receive, or -1 for autodetect.
    public var manualModeIndex: Int {
        get { UserDefaults.standard.object(forKey: Key.manualMode) as? Int ?? -1 }
        set { UserDefaults.standard.set(newValue, forKey: Key.manualMode) }
    }

    // MARK: RX controls

    public var rxMode: SSTVReceiver.RXMode { receiver?.mode ?? .idle }
    public var isReceivingPicture: Bool { receiver?.isReceivingPicture ?? false }

    public var isAuto: Bool { rxMode == .auto }
    public var isManual: Bool {
        if case .manual = rxMode { return true }
        return false
    }

    /// Start / Stop Auto RX (not while Manual RX runs).
    public func toggleAuto() {
        guard let receiver else { return }
        switch receiver.mode {
        case .auto:
            receiver.stop()
            onMessage?("Auto RX stopped", 4)
        case .manual:
            return
        case .idle:
            receiver.startAuto()
            onMessage?("Auto RX: listening for a VIS header…", nil)
        }
        rxStateChanged(after: 0.1)
    }

    /// Start / Stop Manual RX (not while Auto RX runs).
    public func toggleManual() {
        guard let receiver else { return }
        switch receiver.mode {
        case .manual:
            receiver.stop()
            onMessage?("Manual RX stopped", 4)
        case .auto:
            return
        case .idle:
            let i = manualModeIndex
            let mode = SSTVMode.receive.indices.contains(i) ? SSTVMode.receive[i] : nil
            receiver.startManual(mode: mode)
            onMessage?(mode.map { "Manual RX: \($0.name)…" } ?? "Manual RX: looking for line syncs…", nil)
        }
        rxStateChanged(after: 0.1)
    }

    /// Idle: Clear (the RX canvas). Receiving: Halt, which ends the picture
    /// coming in there (decoded, saved) and goes on listening.
    public var clearIsHalt: Bool { rxMode != .idle }
    public var canClear: Bool { rxMode == .idle || isReceivingPicture }

    public func clearOrHalt() {
        if let receiver, receiver.mode != .idle {
            guard receiver.isReceivingPicture else { return }
            receiver.haltPicture()
            onMessage?("Halted", 3)
            rxStateChanged(after: 0.2)
            return
        }
        picture = nil
        oldPicture = nil
        Self.lastPicture = nil
        onCanvas?()
    }

    public func discardOld() {
        if let id = oldID { discardPicture(id) }
    }

    public func discardNew() {
        if let id = currentID, oldID != nil { discardPicture(id) }
    }

    private func rxStateChanged(after delay: Double = 0) {
        guard delay == 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { self?.onRXState?() }
            }
            return
        }
        onRXState?()
    }

    // MARK: Events

    private func handle(_ e: SSTVEvent) {
        guard running else { return }
        switch e {
        case .started(let id, let mode, let off):
            let p = SSTVPicture(id: id, mode: mode)
            p.showsQuality = isAuto                         // as the radio: Auto RX only
            // Only the pictures on the canvas are kept (they are saved as
            // PNG): Auto RX can run for hours.
            pictures = pictures.filter { $0.key == oldID }
            pictures[id] = p
            currentID = id
            picture = p
            onCanvas?()
            let offText = abs(off) >= 5 ? String(format: ", %+.0f Hz off", off) : ""
            onMessage?("Receiving \(mode.name)\(offText)", nil)
            onRXState?()
        case .restarted(let old, let new, let mode):
            let p = SSTVPicture(id: new, mode: mode)
            p.showsQuality = isAuto
            pictures = pictures.filter { $0.key == old }
            pictures[new] = p
            oldID = old
            currentID = new
            oldPicture = pictures[old]
            picture = p
            onCanvas?()
            onMessage?("New \(mode.name) picture: the old one goes on in the corner", nil)
        case .promoted(let id):
            // NEW PIC over first: it is decoded and saved, OLD PIC is the
            // picture again (as on the radio).
            guard id == oldID else { return }
            endSplit(keeping: id)
            if let p = pictures[id] { onMessage?("Receiving \(p.mode.name)  \(Int(p.progress * 100))%", nil) }
        case .rows(let id, let rows):
            guard let p = pictures[id] else { return }
            p.add(rows)
            onCanvas?()
            if id == currentID, !p.isFinal {
                onMessage?("Receiving \(p.mode.name)  \(Int(p.progress * 100))%", nil)
            }
        case .decoding(let id):
            pictures[id]?.showsQuality = false
            onCanvas?()
            if id == currentID { onMessage?("Decoding…", nil) }
        case .finished(let id, let image):
            if let image { pictures[id]?.finish(image) } else if id == currentID { onMessage?("Nothing could be decoded", 4) }
            if id == oldID {
                // The old picture is done and saved: the split ends.
                oldID = nil
                oldPicture = nil
                pictures[id] = nil
            }
            onCanvas?()
            onRXState?()
        case .unsupported(let vis):
            onMessage?("SSTV mode not supported (VIS \(vis))", 4)
        case .noSignal:
            onMessage?("No SSTV picture found", 4)
        }
    }

    /// Discard Old / Discard New: the picture goes at once, whatever the
    /// receiver is doing with it (coming in, being decoded): it is not
    /// saved. The other one stays as the picture.
    private func discardPicture(_ id: Int) {
        guard id == oldID || id == currentID, let other = id == oldID ? currentID : oldID else { return }
        discardedIDs.insert(id)
        receiver?.discard(id: id)
        pictures[id] = nil
        endSplit(keeping: other)
        let name = pictures[other]?.mode.name ?? ""
        onMessage?(pictures[other]?.isFinal == false ? "Picture discarded; receiving \(name)" : "Picture discarded", 4)
        rxStateChanged(after: 0.2)
    }

    /// The split ends: `id` alone on the canvas.
    private func endSplit(keeping id: Int) {
        oldID = nil
        currentID = id
        oldPicture = nil
        picture = pictures[id]
        onCanvas?()
    }

    private func saved(_ name: String?, garbage: Bool, id: Int) {
        guard running else { return }
        if let name {
            let folder = garbage ? SSTVStorage.garbageFolder : SSTVStorage.receivedFolder
            pictures[id]?.savedURL = folder.appendingPathComponent(name)
            if !garbage { onPictureSaved?(folder.appendingPathComponent(name)) }
        }
        if garbage {
            onMessage?(name.map { "Garbage: \($0) went to the Garbage folder" } ?? "Garbage, not saved", 6)
        } else {
            onMessage?(name.map { "Saved: \($0)" } ?? "Picture not saved", 6)
        }
        // Auto RX goes on listening.
        if isAuto {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.running, self.isAuto, self.oldID == nil,
                          self.pictures[self.currentID ?? -1]?.isFinal ?? true else { return }
                    self.onMessage?("Auto RX: listening for a VIS header…", nil)
                }
            }
        }
    }

    // MARK: TX settings

    /// The TX mode (Robot 8 is drawn at 320 × 240 and scaled by the
    /// encoder, as the radio does).
    public var txMode: SSTVMode {
        get {
            let name = UserDefaults.standard.string(forKey: Key.txMode)
            return SSTVMode.transmit.first { $0.name == name } ?? SSTVMode.transmit[4]
        }
        set { UserDefaults.standard.set(newValue.name, forKey: Key.txMode) }
    }

    /// The TX canvas of a mode, in pixels.
    public static func canvasSize(_ m: SSTVMode) -> (width: Int, height: Int) {
        (320, m.height == 120 ? 240 : m.height)
    }

    /// The other station's call ({CALL}): the one of the other digital apps.
    public var dxCall: String {
        get { model.dxCall }
        set { model.dxCall = newValue }
    }

    /// The report ({RST}).
    public var rst: String {
        get { UserDefaults.standard.string(forKey: Key.rst) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Key.rst) }
    }

    /// Placeholders as drawn: an empty call shows as <CALL> (not when
    /// sending).
    public func placeholders(sending: Bool) -> SSTVPlaceholders {
        let st = radio.station
        return SSTVPlaceholders(myCall: st?.callsign ?? "", myName: st?.name ?? "", myQTH: st?.qth ?? "",
                                myLocator: st?.locator ?? "",
                                call: dxCall.isEmpty && !sending ? "<CALL>" : dxCall.uppercased(),
                                rst: rst, mode: txMode.name)
    }

    /// Why the picture cannot be sent (missing call, report…), or nil.
    public func transmitProblem(hasPicture: Bool, texts: [String]) -> String? {
        guard hasPicture else { return "No TX picture: choose one in the TX strip" }
        let up = texts.map { $0.uppercased() }
        if dxCall.isEmpty, up.contains(where: { $0.contains("{CALL}") }) { return "DX call missing" }
        if (radio.station?.callsign ?? "").isEmpty, up.contains(where: { $0.contains("{MYCALL}") }) {
            return "Your call is not set on the radio"
        }
        if rst.isEmpty, up.contains(where: { $0.contains("{RST}") }) { return "Report missing" }
        guard radio.canTransmit, !radio.transmitRequested else { return "Cannot transmit now" }
        return nil
    }

    // MARK: Transmit

    /// The receiver gets no audio while transmitting.
    private final class RXGate: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var paused: Bool {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private let rxGate = RXGate()

    // ALC loop (as FTx).
    private var alcOffset = 0.0
    private var lastCorrection = 0.0
    private var signalStart = 0.0
    public private(set) var sending = false {
        didSet {
            guard sending != oldValue else { return }
            syncSendProgress()
            onTransmit?()
        }
    }
    private var sendTimer: Timer?
    private var sendingMode = SSTVMode.transmit[0]

    /// Sends a picture in the TX mode: `rgb`, the canvas of the mode
    /// (canvasSize) drawn with placeholders(sending: true). Returns why it
    /// cannot, or nil.
    public func transmit(rgb: [UInt8]) -> String? {
        guard radio.canTransmit, !radio.transmitRequested else { return "Cannot transmit now" }
        let mode = txMode
        let size = Self.canvasSize(mode)
        guard var samples = SSTVEncoder.encode(rgb: rgb, width: size.width, height: size.height,
                                               mode: mode, sampleRate: Int(radio.transmitSampleRate))
        else { return "Cannot encode the picture" }
        let gain = model.transmitLevelGain()
        if gain < 0.999 { samples = samples.map { Int16((Double($0) * gain).rounded()) } }
        rxGate.paused = true
        alcOffset = 0
        lastCorrection = 0
        signalStart = Date().timeIntervalSince1970 + 0.5
        sendingMode = mode
        sending = true
        radio.startTransmit(.audio(samples))
        guard radio.transmitRequested else {
            sending = false
            rxGate.paused = false
            return "Transmit refused"
        }
        onMessage?("Sending \(mode.name)", nil)
        return nil
    }

    public func halt() {
        radio.stopTransmit()
    }

    /// The picture's row going out: from the end of the VIS (0.91 s) to the
    /// end, rows evenly in time.
    private func syncSendProgress() {
        guard sending else {
            sendTimer?.invalidate()
            sendTimer = nil
            onSendProgress?(nil)
            return
        }
        guard sendTimer == nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.sending else { return }
                let vis = 0.91
                let picture = max(SSTVEncoder.seconds(self.sendingMode) - vis, 1)
                let t = Date().timeIntervalSince1970 - self.signalStart - vis
                self.onSendProgress?(min(max(t / picture, 0), 1))
            }
        }
        RunLoop.main.add(t, forMode: .common)
        sendTimer = t
        onSendProgress?(0)
    }

    public func radioDidUpdateTransmit(_ radio: Radio) {
        guard sending, !radio.transmitRequested else { return }
        sending = false
        rxGate.paused = false
        // The ALC's correction goes to the level, for the next time.
        if alcOffset != 0 {
            model.digitalLevelDB = min(max(model.digitalLevelDB + alcOffset, AppModel.digitalLevelRange.lowerBound),
                                       AppModel.digitalLevelRange.upperBound)
        }
        onMessage?("Sent", 4)
    }

    /// The ALC loop of FTx, both ways: above 0.5 down by the firmware's
    /// formula, at 0 up until it just moves; at most every 0.4 s, after 1 s.
    public func radioDidUpdateTXMeter(_ radio: Radio) {
        guard sending, let m = radio.txMeter, m.isTransmitting else { return }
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

    // MARK: Spectrum markers

    /// The sync (1200 Hz) and white (2300 Hz) tones around the dial, on the
    /// side the mode puts them.
    private func updateMarkers() {
        guard let dial = radio.frequency else { return }
        let lower = radio.mode.map { [.lsb, .lsbData, .cwr].contains($0) } ?? false
        let s = lower ? -1 : 1
        model.scopeMarkers = [dial + s * 1200, dial + s * 2300]
    }

    public func radioDidUpdateFrequency(_ radio: Radio) {
        if running { updateMarkers() }
    }

    public func radioDidUpdateMode(_ radio: Radio) {
        if running { updateMarkers() }
    }

    // MARK: TX picture kept

    /// The TX picture, kept between launches (Application Support, the
    /// Mac's file).
    private static var savedComposition: SSTVCompositionData?
    private static var saveWork: DispatchWorkItem?

    private static var compositionFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("X6100/SSTVTX.json")
    }

    /// The TX picture kept (nil: none yet).
    public static func loadComposition() -> SSTVCompositionData? {
        if let d = savedComposition { return d }
        guard let url = compositionFile, let json = try? Data(contentsOf: url),
              let d = try? JSONDecoder().decode(SSTVCompositionData.self, from: json) else { return nil }
        savedComposition = d
        return d
    }

    /// Kept in memory, and on disk half a second after the last change.
    public static func storeComposition(_ data: SSTVCompositionData) {
        savedComposition = data
        saveWork?.cancel()
        let work = DispatchWorkItem {
            guard let url = compositionFile, let json = try? JSONEncoder().encode(data) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? json.write(to: url, options: .atomic)
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
}

extension SSTVStorage {
    /// A picture's path as kept in the TX picture and the macros, where it
    /// is now: on the iPad the app's folder moves when the app is installed
    /// again, so a path inside the old Documents folder is looked for in
    /// the current one. Nil if the file is not there.
    public static func locate(_ path: String) -> String? {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) { return path }
        guard let r = path.range(of: "/Documents/", options: .backwards) else { return nil }
        let moved = StorageFolders.pictures.appendingPathComponent(String(path[r.upperBound...])).path
        return fm.fileExists(atPath: moved) ? moved : nil
    }
}
