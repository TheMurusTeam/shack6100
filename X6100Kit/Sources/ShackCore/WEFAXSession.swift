import Foundation
import X6100Kit
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

/// The fax being received, without its view: rows of 1809 pixels as the
/// decoder gives them, kept unchanged, and the same rows with Align
/// (pixels, sideways) and Tilt (the radio's unit, see WEFAX.tiltShift)
/// applied, as shown and saved. At most `maxRows` rows: the oldest go.
public struct WEFAXFax: Sendable {
    public static let maxRows = 4000

    public private(set) var rows: [[UInt8]] = []
    /// Rows dropped before `rows` (Tilt counts from the first row of the fax).
    public private(set) var dropped = 0
    /// The rows with Align and Tilt applied, one after the other, one byte
    /// a pixel (0 black … 255 white), WEFAX.width wide.
    public private(set) var shown: [UInt8] = []
    public private(set) var align = 0
    public private(set) var tilt = 0

    public var rowCount: Int { rows.count }

    public init() {}

    /// Sets Align and Tilt; true if either changed (everything redone).
    @discardableResult
    public mutating func set(align: Int, tilt: Int) -> Bool {
        guard align != self.align || tilt != self.tilt else { return false }
        self.align = align
        self.tilt = tilt
        shown = []
        shown.reserveCapacity(rows.count * WEFAX.width)
        for (i, r) in rows.enumerated() { appendShown(r, index: dropped + i) }
        return true
    }

    public mutating func clear() {
        rows = []
        dropped = 0
        shown = []
    }

    /// Adds rows (those not WEFAX.width wide are skipped); the number added.
    @discardableResult
    public mutating func add(_ new: [[UInt8]]) -> Int {
        var n = 0
        for r in new where r.count == WEFAX.width {
            rows.append(r)
            appendShown(r, index: dropped + rows.count - 1)
            n += 1
        }
        if rows.count > Self.maxRows {
            let extra = rows.count - Self.maxRows
            rows.removeFirst(extra)
            dropped += extra
            shown.removeFirst(extra * WEFAX.width)
        }
        return n
    }

    private mutating func appendShown(_ r: [UInt8], index: Int) {
        let w = WEFAX.width
        let shift = align + WEFAX.tiltShift(row: index, tilt: tilt)
        var out = [UInt8](repeating: 0, count: w)
        // out[x] = r[x - shift], around the line.
        var s = (-shift) % w
        if s < 0 { s += w }
        r.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for x in 0 ..< w {
                    dst[x] = src[s]
                    s += 1
                    if s == w { s = 0 }
                }
            }
        }
        shown.append(contentsOf: out)
    }

    #if canImport(ImageIO)
    /// The fax as shown (Align and Tilt applied); nil without rows.
    public var image: CGImage? {
        guard !rows.isEmpty, let provider = CGDataProvider(data: Data(shown) as CFData) else { return nil }
        return CGImage(width: WEFAX.width, height: rows.count, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: WEFAX.width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
    #endif
}

/// The WEFAX app without its views (receive only), for the iPad (the Mac's
/// WEFAXContextViewController still has its own copy), as the radio's WEFAX
/// app of the 1KO125 firmware, with its decoder (X6100Kit WEFAXLib).
///
/// While it runs the radio is in USB-D with DSP off and a 600–2400 Hz
/// filter, scope zoom 4×, the black and white tones (1075 and 1925 Hz)
/// marked on the spectrum; the dial goes 1.5 kHz below the station.
/// `stop()` puts everything back. The fax stays until the app quits.
///
/// Saved by itself as a PNG in StorageFolders.pictures/WEFAX (with Align
/// and Tilt as set): at the stop tone of an Auto RX fax, and when a fax
/// being received is stopped (Stop Auto/Manual RX, leaving the app), if it
/// has at least 15 s of rows. Names as on the radio, in UTC:
/// wefax-YYYYMMDD-HHMMSS[-CALL].png. Denoise Post Proc.: every saved fax
/// is also cleaned into NAME_pp.png (WEFAXPostProcessing), shown instead
/// of the fax while it is still the one on screen (`showsProcessed`).
///
/// Tilt is remembered per station (country and place of the list), as on
/// the radio: recalled when tuning a station of the list and when an Auto
/// RX fax starts; Auto Slant replaces it with the slant measured on the
/// phasing when there is none, or when it clearly disagrees.
@MainActor
public final class WEFAXSession: RadioObserver {
    public static let radioMode = OperatingMode.usbData
    public static let scopeZoom = 4
    /// The two tones (1075, 1925 Hz) with room for the sidebands and for
    /// tuning a little off.
    public static let filter = FilterEdges(low: 600, high: 2400)
    /// A dial within this of a station of the list is that station.
    public static let stationMatchHz = 1000
    /// Rows a fax needs to be saved (15 s).
    public static let minSaveRows = 30

    public enum Denoise: Int, CaseIterable, Sendable {
        case off, classic, postProc

        public var title: String {
            switch self {
            case .off: return "Off"
            case .classic: return "Classic"
            case .postProc: return "Post Proc."
            }
        }
    }

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// The fax changed: rows added, cleared, Align or Tilt.
    public var onFax: (() -> Void)?
    /// A message to show over the fax; seconds nil: until the next one.
    public var onMessage: ((String, Double?) -> Void)?
    /// Auto/Manual RX started or stopped.
    public var onMode: (() -> Void)?
    /// Align or Tilt changed.
    public var onAlignTilt: (() -> Void)?
    /// The radio was tuned to another station of the list, or off it.
    public var onStation: (() -> Void)?
    /// The radio's frequency changed (the station chosen in the list).
    public var onFrequency: (() -> Void)?
    /// The cleaned fax (Post Proc.) appeared, went or was switched.
    public var onProcessed: (() -> Void)?

    public let stations: [WEFAXFrequency]
    public private(set) var fax = WEFAXSession.savedFax

    private var receiver: WEFAXReceiver?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var zoomBefore: Int?
    private var running = false

    // Auto RX, as dialog_wefax.c follows it.
    private var generationSeen: UInt32 = 0
    private var confirmedSeen = false {
        // The Auto RX fax is over (or Auto RX stopped): if the radio was
        // tuned to another station meanwhile, its Tilt now.
        didSet { if oldValue, !confirmedSeen { recallStationTilt() } }
    }
    /// The station the Auto RX fax running started on (nil: not one of the
    /// list): its measured slant is for that station only.
    private var faxStationKey: String?
    private var shownMode: WEFAXMode = .idle

    // Tilt memory and Auto Slant (dialog_wefax_slant.inc).
    private var userLocked = false
    private var lastStationKey: String?
    private var lastStationHz: Int?

    /// The fax on screen is already in a file (or was cleared).
    private var faxIsSaved = WEFAXSession.savedIsSaved

    // Kept while another app is shown, until quitting.
    private static var savedFax = WEFAXFax()
    private static var savedIsSaved = true
    /// The file of the fax on screen and its rows when saved (Post Proc.
    /// shows the cleaned one only on that fax).
    private static var shownFile: (url: URL, rows: Int)?
    #if canImport(ImageIO)
    private static var savedProcessed: CGImage?
    #endif
    private static var savedShowsProcessed = true

    private enum Key {
        static let zoom = "WEFAXZoom"
        static let tilts = "WEFAXTilts"
        static let autoSlant = "WEFAXAutoSlant"
        static let denoise = "WEFAXDenoise"
        static let postProc = "WEFAXPostProc"
        static let align = "WEFAXAlign"
    }

    /// `stationList`: the text of wefax_stations.txt (nil: the one in the
    /// app's resources).
    public init(stationList: String? = nil) {
        let text = stationList ?? Bundle.main.url(forResource: "wefax_stations", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        stations = WEFAXStations.parse(text)
    }

    public static var saveFolder: URL {
        StorageFolders.pictures.appendingPathComponent("WEFAX", isDirectory: true)
    }

    // MARK: Start and stop

    public func start() {
        guard !running else { return }
        running = true
        fax.set(align: UserDefaults.standard.integer(forKey: Key.align), tilt: fax.tilt)

        observers.append(NotificationCenter.default.addObserver(forName: WEFAXPostProcessing.progress, object: nil,
                                                                queue: .main) { [weak self] n in
            let v = n.userInfo?["value"] as? Double ?? 0
            MainActor.assumeIsolated { self?.onMessage?("Post Proc. \(Int(v * 100))%", 2) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: WEFAXPostProcessing.finished, object: nil,
                                                                queue: .main) { [weak self] n in
            let original = n.object as? URL
            let processed = n.userInfo?["processed"] as? URL
            let error = n.userInfo?["error"] as? String
            let seconds = n.userInfo?["seconds"] as? Double ?? 0
            MainActor.assumeIsolated { self?.postProcFinished(original, processed, error, seconds) }
        })

        let ref = WeakRef(self)
        let receiver = WEFAXReceiver { rows in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ref.value?.received(rows) }
            }
        }
        receiver.denoise = denoise != .off
        self.receiver = receiver
        radio.audio.setSink { samples in receiver.process(samples) }
        radio.addObserver(self)

        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        model.session.enter(mode: Self.radioMode, filter: Self.filter)
        zoomBefore = radio.scopeZoom
        radio.setScopeZoom(Self.scopeZoom)
        frequencyChanged()
    }

    public func stop() {
        guard running else { return }
        timer?.invalidate()
        timer = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        radio.audio.setSink(nil)
        radio.removeObserver(self)
        // A fax being received is saved as it is.
        if mode == .manual || (mode == .auto && confirmedSeen) { saveFax() }
        receiver?.mode = .idle
        receiver = nil
        running = false
        Self.savedFax = fax
        Self.savedIsSaved = faxIsSaved
        model.scopeMarkers = []
        if let z = zoomBefore, z != Self.scopeZoom { radio.setScopeZoom(z) }
        model.session.exit()
    }

    // MARK: Stations

    /// The station of the list the radio is tuned to (within 1 kHz).
    public var currentStation: WEFAXFrequency? {
        guard let dial = radio.frequency else { return nil }
        let hz = dial + WEFAX.centerHz
        return stations.min { abs($0.hz - hz) < abs($1.hz - hz) }
            .flatMap { abs($0.hz - hz) <= Self.stationMatchHz ? $0 : nil }
    }

    /// The index of the station the dial is exactly on (the one chosen).
    public var exactStationIndex: Int? {
        guard let dial = radio.frequency else { return nil }
        return stations.firstIndex { WEFAX.dialHz(station: $0.hz) == dial }
    }

    /// Tunes the radio to a station of the list (the dial 1.5 kHz below).
    public func choose(_ index: Int) {
        guard stations.indices.contains(index) else { return }
        radio.setFrequency(WEFAX.dialHz(station: stations[index].hz))
    }

    public static func khz(_ hz: Int) -> String {
        String(format: "%.1f", Double(hz) / 1000)
    }

    private func frequencyChanged() {
        if let dial = radio.frequency {
            model.scopeMarkers = [dial + WEFAX.blackHz, dial + WEFAX.whiteHz]
        }
        let station = currentStation
        if station?.hz != lastStationHz {
            lastStationHz = station?.hz
            onStation?()
        }
        recallStationTilt()
        onFrequency?()
    }

    public func radioDidUpdateFrequency(_ radio: Radio) {
        guard running else { return }
        frequencyChanged()
    }

    // MARK: Receiving

    public var mode: WEFAXMode { receiver?.mode ?? .idle }

    private func received(_ rows: [[UInt8]]) {
        guard running, let receiver else { return }
        // Auto RX: rows belong to a confirmed fax only. Those of a new fax
        // can come before tick() sees it confirmed: the fax on screen is
        // done first (otherwise they would be added to it, and it would be
        // saved and cleaned a second time). Those still on their way when
        // the stop tone ended a fax belong to none.
        if receiver.mode == .auto, !confirmedSeen {
            guard receiver.status.faxConfirmed else { return }
            faxConfirmed()
        }
        guard fax.add(rows) > 0 else { return }
        dropProcessed()
        faxIsSaved = false
        onFax?()
        // Auto RX: a fax as long as the view keeps is saved, and the
        // receiver waits for the next start tone (as the radio).
        if fax.rowCount >= WEFAXFax.maxRows, confirmedSeen, receiver.mode == .auto {
            saveFax()
            onMessage?("Fax too long – saved, awaiting the next one", nil)
            generationSeen = 0
            confirmedSeen = false
            receiver.mode = .auto
        }
    }

    /// Clears the fax on screen (a new one starts).
    private func clearScreen() {
        fax.clear()
        dropProcessed()
        faxIsSaved = true
        onFax?()
    }

    /// Start / Stop Auto RX (not while Manual RX runs).
    public func toggleAuto() {
        guard let receiver else { return }
        switch receiver.mode {
        case .auto:
            // Stop: the picture stays, saved if a fax was coming in.
            receiver.mode = .idle
            onMessage?("Auto decoder stopped", 4)
            if confirmedSeen { saveFax() }
            confirmedSeen = false
        case .manual:
            return
        case .idle:
            generationSeen = 0
            confirmedSeen = false
            receiver.mode = .auto
            clearScreen()
            resetAlign()
            onMessage?("Awaiting WEFAX header…", nil)
        }
        modeChanged()
    }

    /// Start / Stop Manual RX (not while Auto RX runs).
    public func toggleManual() {
        guard let receiver else { return }
        switch receiver.mode {
        case .manual:
            receiver.mode = .idle
            onMessage?("Manual decoder stopped", 4)
            saveFax()
        case .auto:
            return
        case .idle:
            receiver.mode = .manual
            clearScreen()
            onMessage?("Manual decoder started", 4)
        }
        modeChanged()
    }

    /// Not while Auto RX is on: an automatic fax must not be wiped.
    public var canClear: Bool { mode != .auto }

    public func clear() {
        guard canClear else { return }
        clearScreen()
    }

    private func modeChanged() {
        shownMode = mode
        onMode?()
    }

    /// Auto RX as dialog_wefax.c follows it: a new start tone, the fax
    /// confirmed, the stop tone; and the slant measured on the phasing.
    private func tick() {
        guard running, let receiver else { return }
        let s = receiver.status
        if s.mode != shownMode { modeChanged() }
        if s.mode == .auto {
            if s.startGeneration != generationSeen {
                if confirmedSeen {
                    // A start tone in the middle of a fax: it starts over.
                    saveFax()   // what came before the new start tone
                    clearScreen()
                    if !faxStarted() { onMessage?("Fax restarted", 4) }
                }
                generationSeen = s.startGeneration
            }
            if s.faxConfirmed, !confirmedSeen { faxConfirmed() }
            if s.stopDetected {
                // Over: saved, and it stays on screen; Auto RX waits for
                // the next one, which clears it when confirmed.
                onMessage?("Fax complete – awaiting the next one", nil)
                saveFax()
                generationSeen = 0
                confirmedSeen = false
                receiver.mode = .auto
            }
        }
        if let m = receiver.takeSlant() { slantMeasured(px: m.px, se: m.se) }
    }

    /// An Auto RX fax is confirmed: the one on screen is saved (if it was
    /// not yet) and cleared.
    private func faxConfirmed() {
        confirmedSeen = true
        saveFax()
        clearScreen()
        if !faxStarted() { onMessage?("Fax started", 4) }
    }

    // MARK: Align, Tilt, Auto Slant, Denoise

    public static let alignRange = -1300 ... 1300
    public static let alignStep = 8
    public static let tiltRange = -400 ... 400
    public static let tiltStep = 10

    public func setAlign(_ a: Int) {
        let a = min(max(a, Self.alignRange.lowerBound), Self.alignRange.upperBound)
        UserDefaults.standard.set(a, forKey: Key.align)
        if fax.set(align: a, tilt: fax.tilt) { faxRedone() }
        onAlignTilt?()
    }

    /// Tilt set by the user: it wins for the rest of an Auto RX fax, and is
    /// remembered for the station.
    public func userSetTilt(_ t: Int) {
        setTilt(min(max(t, Self.tiltRange.lowerBound), Self.tiltRange.upperBound))
        if mode == .auto, confirmedSeen { userLocked = true }
        store(tilt: fax.tilt)
    }

    private func setTilt(_ t: Int) {
        if fax.set(align: fax.align, tilt: t) { faxRedone() }
        onAlignTilt?()
    }

    private func faxRedone() {
        dropProcessed()
        onFax?()
    }

    public var autoSlant: Bool {
        get { UserDefaults.standard.object(forKey: Key.autoSlant) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Key.autoSlant)
            onMessage?("Auto Slant \(newValue ? "ON" : "OFF")", 4)
        }
    }

    /// Off, Classic (the demodulator made for selective fading, with a light
    /// sharpening), Post Proc. (Classic, and every saved fax cleaned by the
    /// radio's neural network).
    public var denoise: Denoise {
        get {
            let d = UserDefaults.standard
            guard d.object(forKey: Key.denoise) as? Bool ?? true else { return .off }
            return d.bool(forKey: Key.postProc) ? .postProc : .classic
        }
        set {
            UserDefaults.standard.set(newValue != .off, forKey: Key.denoise)
            UserDefaults.standard.set(newValue == .postProc, forKey: Key.postProc)
            receiver?.denoise = newValue != .off
            onMessage?("Denoise \(newValue == .off ? "OFF" : newValue.title)", 4)
        }
    }

    /// Normal: the fax at the width of the view, scrolling. Full: the whole fax.
    public var zoomIsFull: Bool {
        get { UserDefaults.standard.integer(forKey: Key.zoom) == 1 }
        set { UserDefaults.standard.set(newValue ? 1 : 0, forKey: Key.zoom) }
    }

    private var tilts: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: Key.tilts) as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Key.tilts) }
    }

    private func store(tilt: Int) {
        guard let key = currentStation?.stationKey else { return }
        tilts[key] = tilt
    }

    /// Auto RX: the phasing lines the fax up, so a manual Align (set for a
    /// Manual RX fax, or during the last fax) would only move it off: back
    /// to 0 when Auto RX starts and at every new fax (2026-12-06).
    private func resetAlign() {
        if fax.align != 0 { setAlign(0) }
    }

    /// Another station of the list: its Tilt (0 without memory); off the
    /// list the Tilt stays. Not while an Auto RX fax runs: the fax keeps
    /// its Tilt, the new station's comes when the fax is over or with the
    /// next one (2026-12-06).
    private func recallStationTilt() {
        guard !(mode == .auto && confirmedSeen) else { return }
        let key = currentStation?.stationKey
        guard key != lastStationKey else { return }
        lastStationKey = key
        if let key { setTilt(tilts[key] ?? 0) }
    }

    /// An Auto RX fax started: Align 0, the station's Tilt. True when it
    /// said so.
    private func faxStarted() -> Bool {
        userLocked = false
        resetAlign()
        faxStationKey = currentStation?.stationKey
        lastStationKey = faxStationKey
        guard let key = currentStation?.stationKey else { return false }
        guard let t = tilts[key] else {
            setTilt(0)
            return false
        }
        setTilt(t)
        onMessage?(String(format: "Fax started – Tilt %+ld (memory)", t), 4)
        return true
    }

    /// The slant measured on the phasing of an Auto RX fax.
    private func slantMeasured(px: Float, se: Float) {
        let tilt = WEFAX.tilt(slant: px)
        // Measured on the fax of the station it started on: tuned elsewhere
        // since, it is not that station's (and must not be stored for the
        // new one).
        guard currentStation?.stationKey == faxStationKey else { return }
        guard autoSlant, mode == .auto, !userLocked else { return }
        if let key = currentStation?.stationKey, let memory = tilts[key],
           Float(abs(tilt - memory)) <= WEFAX.tiltTolerance(se: se) {
            return      // agrees with the memory: kept
        }
        setTilt(tilt)
        store(tilt: tilt)
        onMessage?(String(format: "Auto Slant: Tilt %+ld", tilt), 4)
    }

    // MARK: Post Proc.

    #if canImport(ImageIO)
    /// The cleaned fax of the fax on screen, if there is one.
    public private(set) var processed: CGImage? = {
        guard let p = WEFAXSession.savedProcessed, WEFAXSession.shownFile?.rows == WEFAXSession.savedFax.rowCount,
              WEFAXSession.savedIsSaved else { return nil }
        return p
    }()
    #endif

    /// The cleaned fax is shown instead of the fax (Original / Processed).
    public var showsProcessed: Bool {
        get { Self.savedShowsProcessed }
        set {
            Self.savedShowsProcessed = newValue
            onProcessed?()
        }
    }

    public var hasProcessed: Bool {
        #if canImport(ImageIO)
        return processed != nil
        #else
        return false
        #endif
    }

    /// The fax changed (rows, Align, Tilt, Clear): the cleaned one no
    /// longer matches it.
    private func dropProcessed() {
        #if canImport(ImageIO)
        guard processed != nil else { return }
        processed = nil
        Self.savedProcessed = nil
        onProcessed?()
        #endif
    }

    /// A fax cleaned (any: it may have been saved before the app opened).
    private func postProcFinished(_ original: URL?, _ processed: URL?, _ error: String?, _ seconds: Double) {
        guard running else { return }
        if let error {
            onMessage?("Post Proc. failed: \(error)", 8)
            return
        }
        guard let processed else { return }
        onMessage?(String(format: "Post Proc. saved: %@ (%.0f s)", processed.lastPathComponent, seconds), 8)
        #if canImport(ImageIO)
        // Shown if the fax on screen is still that one.
        guard let original, let shown = Self.shownFile, shown.url == original, shown.rows == fax.rowCount, faxIsSaved,
              let src = CGImageSourceCreateWithURL(processed as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
        self.processed = image
        Self.savedProcessed = image
        Self.savedShowsProcessed = true
        onProcessed?()
        #endif
    }

    // MARK: Saving

    /// The fax on screen in a PNG file, once; off the main thread.
    private func saveFax() {
        #if canImport(ImageIO)
        guard !faxIsSaved, fax.rowCount >= Self.minSaveRows, let image = fax.image else { return }
        faxIsSaved = true
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let call = (currentStation?.call ?? "").replacingOccurrences(of: "/", with: "-")
        let name = "wefax-\(f.string(from: Date()))\(call.isEmpty ? "" : "-\(call)").png"
        let folder = Self.saveFolder
        let url = folder.appendingPathComponent(name)
        let rows = fax.rowCount
        let pixels = denoise == .postProc ? fax.shown : nil
        Self.shownFile = (url, rows)
        dropProcessed()
        let ref = WeakRef(self)
        DispatchQueue.global(qos: .utility).async {
            var error: String?
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, image, nil)
                    if !CGImageDestinationFinalize(dest) { error = "cannot write the PNG" }
                } else {
                    error = "cannot create the PNG"
                }
            } catch let e {
                error = e.localizedDescription
            }
            let failure = error
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Post Proc.: also with the app closed (it goes on in
                    // the background).
                    if failure == nil, let pixels {
                        WEFAXPostProcessing.shared.enqueue(original: url, gray: pixels, width: WEFAX.width, height: rows)
                    }
                    guard let self = ref.value, self.running else { return }
                    if let error = failure {
                        self.onMessage?("Fax save failed: \(error)", 8)
                    } else {
                        self.onMessage?("Fax saved: \(name)", 6)
                    }
                }
            }
        }
        #endif
    }
}
