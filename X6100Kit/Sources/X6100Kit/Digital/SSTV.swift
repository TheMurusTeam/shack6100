import Foundation
import SSTVLib

/// An SSTV mode, as the 1KO125 firmware's decoder knows it.
public struct SSTVMode: Hashable, Sendable, CustomStringConvertible {
    public let raw: UInt32

    var c: sstv_mode_t { sstv_mode_t(rawValue: raw) }

    init(_ m: sstv_mode_t) { raw = m.rawValue }

    public var description: String { name }

    public var name: String {
        switch c {
        case SSTV_MODE_ROBOT8_BW: return "Robot 8"
        case SSTV_MODE_ROBOT24: return "Robot 24"
        case SSTV_MODE_ROBOT36: return "Robot 36"
        case SSTV_MODE_ROBOT72: return "Robot 72"
        case SSTV_MODE_MARTIN_M1: return "Martin M1"
        case SSTV_MODE_MARTIN_M2: return "Martin M2"
        case SSTV_MODE_MARTIN_M3: return "Martin M3"
        case SSTV_MODE_MARTIN_M4: return "Martin M4"
        case SSTV_MODE_SCOTTIE_S1: return "Scottie S1"
        case SSTV_MODE_SCOTTIE_S2: return "Scottie S2"
        case SSTV_MODE_SCOTTIE_S3: return "Scottie S3"
        case SSTV_MODE_SCOTTIE_S4: return "Scottie S4"
        case SSTV_MODE_SCOTTIE_DX: return "Scottie DX"
        case SSTV_MODE_PD50: return "PD50"
        case SSTV_MODE_PD90: return "PD90"
        case SSTV_MODE_SC2_60: return "SC2-60"
        case SSTV_MODE_SC2_120: return "SC2-120"
        case SSTV_MODE_SC2_180: return "SC2-180"
        default: return "Unknown"
        }
    }

    /// Picture size: Robot 8 160 × 120, Robot 24/36/72 320 × 240, the
    /// others 320 × 256.
    public var width: Int { c == SSTV_MODE_ROBOT8_BW ? 160 : 320 }
    /// Black and white (Robot 8): only the brightness goes on the air.
    public var isMonochrome: Bool { c == SSTV_MODE_ROBOT8_BW }
    public var height: Int {
        switch c {
        case SSTV_MODE_ROBOT8_BW: return 120
        case SSTV_MODE_ROBOT24, SSTV_MODE_ROBOT36, SSTV_MODE_ROBOT72: return 240
        default: return 256
        }
    }

    /// Nominal length of the picture (the firmware's live_mode_seconds).
    public var seconds: Double {
        switch c {
        case SSTV_MODE_ROBOT8_BW: return 8
        case SSTV_MODE_ROBOT36: return 36.5
        case SSTV_MODE_ROBOT72: return 72.5
        case SSTV_MODE_MARTIN_M1: return 115
        case SSTV_MODE_MARTIN_M2: return 59
        case SSTV_MODE_SCOTTIE_S1: return 111
        case SSTV_MODE_SCOTTIE_S2: return 72
        case SSTV_MODE_SCOTTIE_DX: return 270
        case SSTV_MODE_PD50: return 50
        case SSTV_MODE_PD90: return 90.5
        case SSTV_MODE_SC2_60: return 62
        case SSTV_MODE_SC2_120: return 122
        case SSTV_MODE_SC2_180: return 182.5
        case SSTV_MODE_ROBOT24: return 24.5
        case SSTV_MODE_MARTIN_M3: return 57.5
        case SSTV_MODE_MARTIN_M4: return 29.5
        case SSTV_MODE_SCOTTIE_S3: return 55.5
        case SSTV_MODE_SCOTTIE_S4: return 36
        default: return 120
        }
    }

    /// The modes Manual RX can be set to (Autodetect is nil).
    public static let receive: [SSTVMode] = [
        SSTV_MODE_ROBOT8_BW, SSTV_MODE_ROBOT24, SSTV_MODE_ROBOT36, SSTV_MODE_ROBOT72,
        SSTV_MODE_MARTIN_M1, SSTV_MODE_MARTIN_M2, SSTV_MODE_MARTIN_M3, SSTV_MODE_MARTIN_M4,
        SSTV_MODE_SCOTTIE_S1, SSTV_MODE_SCOTTIE_S2, SSTV_MODE_SCOTTIE_S3, SSTV_MODE_SCOTTIE_S4,
        SSTV_MODE_SCOTTIE_DX, SSTV_MODE_PD50, SSTV_MODE_PD90,
        SSTV_MODE_SC2_60, SSTV_MODE_SC2_120, SSTV_MODE_SC2_180,
    ].map(SSTVMode.init)

    /// The modes the radio transmits.
    public static let transmit: [SSTVMode] = [
        SSTV_MODE_ROBOT8_BW, SSTV_MODE_ROBOT36, SSTV_MODE_ROBOT72,
        SSTV_MODE_MARTIN_M1, SSTV_MODE_MARTIN_M2, SSTV_MODE_SCOTTIE_S1, SSTV_MODE_SCOTTIE_S2,
    ].map(SSTVMode.init)
}

public enum SSTV {
    public static let decoderRate = Int(SSTV_SAMPLE_RATE)
    /// Thresholds for a VIS (sstv/vis.c accepts from 0.50). Listening: the
    /// firmware's.
    static let minScoreListen: Float = 0.65
    /// A VIS over a picture coming in (restart). Lower than the firmware's
    /// 0.80 / 0.25 (2026-11-29): with the old picture still underneath at
    /// about the same level a clear VIS scores 0.60-0.64 and was lost.
    /// Inside pictures the detector never went above 0.36 (56 pictures,
    /// 7 modes, grey/stripes/noise, with and without noise), and the new
    /// picture's line syncs must still confirm it.
    static let minScoreRestart: Float = 0.58
    static let minScoreUnsupported: Float = 0.70
    static let minLeaderRestart: Float = 0.10
    static let restartConfirmSeconds = 3.0
    /// GARBAGE_P: garbage from this probability on.
    public static let garbageThreshold = 0.8

    /// The firmware's save_rx_picture / denoise_ml: ML on the picture as
    /// decoded, only if it is noisy (a clean one is left as it is); the
    /// classic denoiser for CLASSIC, and for ML when the model is missing
    /// or the network cannot run. Returns what was done.
    static func denoise(_ rgb: inout [UInt8], width: Int, rows: Int, mode: SSTVDenoise) -> SSTVDenoise {
        guard mode != .off, rows > 0, rgb.count >= width * rows * 3 else { return .off }
        if mode == .ml, let net = SSTVNeuralDenoiser.shared {
            var st = sstv_denoise_stats_t()
            let noisy = rgb.withUnsafeBufferPointer { sstv_denoise_measure($0.baseAddress, Int32(width), Int32(rows), &st) }
            if noisy >= 0 {
                if noisy == 0 || st.rows < 5 { return .off }          // clean: left as it is
                if net.run(&rgb, width: width, rows: Int(st.rows)) { return .ml }
            }
        }
        rgb.withUnsafeMutableBufferPointer { _ = sstv_denoise($0.baseAddress, Int32(width), Int32(rows), nil) }
        return .classic
    }
}

/// The firmware's SSTV ML denoiser (SSTVLib sstv_dnn.c) with its model
/// (sstv_dnn.bin): the same code and model as the radio.
public final class SSTVNeuralDenoiser: @unchecked Sendable {
    private let model: OpaquePointer
    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: SSTVNeuralDenoiser?
    nonisolated(unsafe) private static var tried = false
    nonisolated(unsafe) private static var url: URL?

    /// The model file (the app's resources); set before the first ML denoise.
    public static var modelURL: URL? {
        get { lock.withLock { url } }
        set { lock.withLock { url = newValue; tried = false; loaded = nil } }
    }

    /// The model of `modelURL`, read once; nil if it cannot be read.
    public static var shared: SSTVNeuralDenoiser? {
        lock.withLock {
            if !tried {
                tried = true
                loaded = url.flatMap { SSTVNeuralDenoiser(modelURL: $0) }
            }
            return loaded
        }
    }

    public init?(modelURL: URL) {
        guard let m = sstv_dnn_load(modelURL.path) else { return nil }
        model = m
    }

    deinit { sstv_dnn_free(model) }

    public func multiplyAdds(width: Int, height: Int) -> Double { sstv_dnn_macs(model, Int32(width), Int32(height)) }
    public static var hasNEON: Bool { sstv_dnn_has_neon() != 0 }

    /// Cleans the first `rows` rows of `rgb` (width × 3 bytes a row) in
    /// place; false if out of memory (`rgb` untouched).
    public func run(_ rgb: inout [UInt8], width: Int, rows: Int, plainC: Bool = false) -> Bool {
        guard width > 0, rows > 0, rgb.count >= width * rows * 3 else { return false }
        Self.lock.lock()            // sstv_dnn_progress and sstv_dnn_generic are global
        defer { Self.lock.unlock() }
        sstv_dnn_generic = plainC ? 1 : 0
        defer { sstv_dnn_generic = 0 }
        let threads = Int32(min(8, max(1, ProcessInfo.processInfo.activeProcessorCount - 2)))
        return rgb.withUnsafeMutableBufferPointer {
            sstv_dnn_run(model, $0.baseAddress, Int32(width), Int32(rows), threads) == 0
        }
    }
}

/// A received picture: width × height, 3 bytes (RGB) per pixel.
/// The firmware's Denoise: OFF, CLASSIC (sstv_denoise.c), ML (the neural
/// denoiser sstv_dnn.c on a noisy picture; the classic one if the model is
/// missing).
public enum SSTVDenoise: Int, Sendable {
    case off, classic, ml
}

public struct SSTVImage: Sendable {
    public var width: Int
    public var height: Int
    /// The picture to show: denoised, if it was.
    public var rgb: [UInt8]
    /// The picture as decoded, when `rgb` is denoised (nil: `rgb` is it).
    public var original: [UInt8]? = nil
    /// The denoiser `rgb` went through (.off: none; with ML a clean picture
    /// is left as it is).
    public var denoisedBy = SSTVDenoise.off
    public var mode: SSTVMode
    /// Rows the decoder gave (the rest is black).
    public var rows: Int
    public var time: Date
    /// The firmware's garbage model on the picture as decoded (0…1).
    public var garbageProbability: Double? = nil
    /// Garbage and "Discard garbage" on: not denoised, saved apart.
    public var isGarbage = false
}

/// One row of the picture coming in, as the progressive display draws it.
public struct SSTVRow: Sendable {
    public var index: Int
    /// width × 3 bytes.
    public var rgb: [UInt8]
}

public enum SSTVEvent: Sendable {
    /// A picture starts (Auto RX: its VIS; Manual RX: the line syncs locked).
    case started(id: Int, mode: SSTVMode, offsetHz: Float)
    /// A new VIS (confirmed by its line syncs) over the picture coming in:
    /// that one goes on as the old picture, the new one starts.
    case restarted(oldID: Int, newID: Int, mode: SSTVMode)
    /// Split: NEW PIC is over first (a shorter mode); OLD PIC `id` goes on
    /// alone as the picture, as on the radio.
    case promoted(id: Int)
    case rows(id: Int, rows: [SSTVRow])
    /// Capture over: the final decode runs.
    case decoding(id: Int)
    /// The final picture (nil: nothing could be decoded).
    case finished(id: Int, image: SSTVImage?)
    /// A VIS of a mode the decoder does not have.
    case unsupported(vis: Int)
    /// Manual RX found no SSTV line structure.
    case noSignal(id: Int)
}

/// SSTV receive as the firmware's SSTV app does it (dialog_sstv_rx.inc),
/// with its decoder (SSTVLib): Auto RX listens for VIS headers, captures
/// the picture, draws it as it comes, decodes it in full at the end; a new
/// VIS during a picture, confirmed by its line syncs, starts a new one
/// while the old goes on (split). Manual RX captures from now with a mode
/// or autodetect, until the line syncs stop.
///
/// `process` may be called from the audio thread: the work runs on a queue
/// of its own, the final decode on another; events come from those queues.
public final class SSTVReceiver: @unchecked Sendable {
    public enum RXMode: Sendable, Equatable {
        case idle, auto
        /// Mode chosen, or nil for autodetect.
        case manual(SSTVMode?)
    }

    private let queue = DispatchQueue(label: "SSTVReceiver")
    private let decodeQueue = DispatchQueue(label: "SSTVReceiver.decode", qos: .utility)
    private let onEvent: @Sendable (SSTVEvent) -> Void
    private var resampler: Resampler

    private static let sr = Int(SSTV_SAMPLE_RATE)
    private static let ringSize = sr * 2            // SSTV_PREBUF_SAMPLES
    private static let window = sr                  // SSTV_VIS_WINDOW_SAMPLES
    private static let step = sr / 20               // SSTV_VIS_CHECK_STEP
    private static let retryShift = sr / 40         // SSTV_VIS_RETRY_SHIFT, 25 ms
    private static let maxManualSeconds = 300.0     // SSTV_CONT_MAX_SECONDS
    private static let detectSeconds = 30.0

    private var ring = [Float](repeating: 0, count: SSTVReceiver.ringSize)
    private var ringPos = 0
    private var ringCount = 0
    private var total: UInt64 = 0
    private var nextWindowEnd: UInt64 = 0
    /// VIS windows must start here or later (not the VIS of the current picture).
    private var scanFloor: UInt64 = 0

    private var rxMode: RXMode = .idle
    private var current: Capture?
    private var old: Capture?
    private var candidate: (mode: SSTVMode, visEnd: UInt64, offset: Float)?
    private var nextID = 1
    private var lastUnsupported: (vis: Int, at: UInt64)?
    private var denoiseOn = SSTVDenoise.classic
    private var discardGarbageOn = false

    public init(sampleRate: Int = 16_000, onEvent: @escaping @Sendable (SSTVEvent) -> Void) {
        self.onEvent = onEvent
        resampler = Resampler(from: sampleRate, to: Self.sr)
    }

    /// The denoiser on the final picture (the firmware's Denoise). ML needs
    /// SSTVNeuralDenoiser.modelURL.
    public var denoise: SSTVDenoise {
        get { queue.sync { denoiseOn } }
        set { queue.async { self.denoiseOn = newValue } }
    }

    /// The firmware's "Discard garbage": a picture the garbage model calls
    /// garbage is not denoised and is marked (isGarbage), to be saved apart.
    public var discardGarbage: Bool {
        get { queue.sync { discardGarbageOn } }
        set { queue.async { self.discardGarbageOn = newValue } }
    }

    public var mode: RXMode { queue.sync { rxMode } }

    /// Auto RX: listens for VIS headers.
    public func startAuto() {
        queue.async {
            self.endAll(decode: true)
            self.rxMode = .auto
            self.scanFloor = self.total
            self.nextWindowEnd = 0
        }
    }

    /// Manual RX: captures from now, with `mode` or autodetect (nil).
    public func startManual(mode: SSTVMode?) {
        queue.async {
            self.endAll(decode: true)
            self.rxMode = .manual(mode)
            self.scanFloor = self.total          // a VIS from now on hands over to Auto RX
            self.nextWindowEnd = 0
            let c = Capture(id: self.takeID(), manual: true, forced: mode, startAbs: self.total,
                            target: Int(((mode?.seconds ?? Self.maxManualSeconds - 5) + 5) * Double(Self.sr)))
            if let mode { c.startPreview(mode: mode, row0: -1) }
            self.current = c
            if let mode { self.onEvent(.started(id: c.id, mode: mode, offsetHz: 0)) }
        }
    }

    /// Auto RX: ends the picture coming in now (decoded as far as it got)
    /// and listens for the next VIS. Manual RX: as `stop()`.
    public func haltPicture() {
        queue.async {
            switch self.rxMode {
            case .auto:
                self.endAll(decode: true)
                self.scanFloor = self.total
            case .manual:
                self.endAll(decode: true)
                self.rxMode = .idle
            case .idle:
                break
            }
        }
    }

    /// Split, Discard Old / Discard New: stops receiving picture `id`,
    /// which is not decoded (so not saved). OLD PIC: NEW PIC goes on alone.
    /// NEW PIC: OLD PIC is the picture again (a new VIS can split it
    /// again), or, if OLD PIC is already over, Auto RX listens. A picture
    /// whose capture is already over is not stopped here: its decode goes
    /// on, and the app does not keep it.
    public func discard(id: Int) {
        queue.async {
            if let o = self.old, o.id == id {
                self.end(o, decode: false)
            } else if let c = self.current, c.id == id {
                self.candidate = nil
                if let o = self.old {
                    self.old = nil
                    self.current = o
                    self.scanFloor = self.total
                } else {
                    self.end(c, decode: false)
                }
            }
        }
    }

    /// True while a split is on (OLD and NEW PIC).
    public var isSplit: Bool { queue.sync { old != nil } }

    /// True while a picture is coming in.
    public var isReceivingPicture: Bool { queue.sync { current != nil } }

    /// Stops; a picture coming in is decoded as far as it got.
    public func stop() {
        queue.async {
            self.endAll(decode: true)
            self.rxMode = .idle
        }
    }

    public func process(_ samples: [Int16]) {
        queue.async { self.work(samples) }
    }

    private func takeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    // MARK: Work (on queue)

    private func work(_ samples: [Int16]) {
        let x = resampler.process(samples)
        guard !x.isEmpty else { return }
        for v in x {
            ring[ringPos] = v
            ringPos = (ringPos + 1) % Self.ringSize
            if ringCount < Self.ringSize { ringCount += 1 }
        }
        total += UInt64(x.count)

        for c in [old, current].compactMap({ $0 }) { feed(c, x) }
        if rxMode != .idle { scanVIS() }
        for c in [old, current].compactMap({ $0 }) { preview(c) }
        checkCandidate()
        checkEnds()
    }

    private func feed(_ c: Capture, _ x: [Float]) {
        let n = c.append(x)
        guard c.manual, n > 0 else { return }
        let st = c.status
        if !c.locked, st.state != SSTV_LS_SEARCH {
            c.locked = true
            let m = SSTVMode(st.mode)
            if c.forced == nil {
                c.detected = m
                // Autodetect: the picture's length from Start.
                let limit = Int((sstv_linesync_picture_seconds(st.mode) + 5) * Double(Self.sr))
                c.target = min(c.target, limit)
                c.startPreview(mode: m, row0: -1)
                onEvent(.started(id: c.id, mode: m, offsetHz: 0))
            }
        }
    }

    private func scanVIS() {
        let oldest = total - UInt64(ringCount)
        let floor = max(oldest, scanFloor)
        if nextWindowEnd < floor + UInt64(Self.window) { nextWindowEnd = floor + UInt64(Self.window) }
        var window = [Float](repeating: 0, count: Self.window)
        while nextWindowEnd <= total {
            let end = nextWindowEnd
            nextWindowEnd += UInt64(Self.step)
            copyWindow(start: end - UInt64(Self.window), into: &window)
            var info = sstv_info_t()
            var res = sstv_vis_result_t()
            var found = window.withUnsafeBufferPointer {
                sstv_vis_detect($0.baseAddress, Int32(Self.window), &info, &res)
            }
            var winStart = end - UInt64(Self.window)
            // As the firmware (live_detect_vis_retry): a header near the
            // edge of the window can be missed in two windows in a row;
            // when the leaders and the start bit were found, the window
            // 25 ms earlier is tried too.
            let retryStart = winStart >= UInt64(Self.retryShift) ? winStart - UInt64(Self.retryShift) : 0
            if !found, res.near_miss, winStart >= UInt64(Self.retryShift), retryStart >= floor {
                copyWindow(start: retryStart, into: &window)
                var info2 = sstv_info_t()
                var res2 = sstv_vis_result_t()
                if window.withUnsafeBufferPointer({ sstv_vis_detect($0.baseAddress, Int32(Self.window), &info2, &res2) }) {
                    found = true
                    info = info2
                    res = res2
                    winStart = retryStart
                }
            }
            if !found {
                if res.unsupported_vis >= 0, res.score >= SSTV.minScoreUnsupported {
                    let vis = Int(res.unsupported_vis)
                    if lastUnsupported.map({ $0.vis != vis || total - $0.at > UInt64(10 * Self.sr) }) ?? true {
                        lastUnsupported = (vis, total)
                        onEvent(.unsupported(vis: vis))
                    }
                }
                continue
            }
            let mode = SSTVMode(info.mode)
            // A gap in the header delays its end: start + slip + 0.910 s.
            let visEnd = winStart + UInt64((Double(res.start_s + res.slip_s) + 0.910) * Double(Self.sr))
            if let cur = current, cur.manual {
                // Manual RX: a VIS hands over to Auto RX, as the radio: the
                // Manual picture is decoded as far as it got, Auto RX takes
                // the new one from its VIS.
                guard res.score >= SSTV.minScoreListen else { continue }
                self.end(cur, decode: cur.forced != nil || cur.locked)
                rxMode = .auto
                startAuto(mode: mode, visEnd: visEnd, offset: res.offset_hz)
                return
            } else if let cur = current {
                guard candidate == nil, res.score >= SSTV.minScoreRestart,
                      res.leader_q >= SSTV.minLeaderRestart, visEnd > cur.startAbs + UInt64(Self.sr) else { continue }
                candidate = (mode, visEnd, res.offset_hz)
                scanFloor = visEnd
            } else if current == nil {
                guard res.score >= SSTV.minScoreListen else { continue }
                startAuto(mode: mode, visEnd: visEnd, offset: res.offset_hz)
                return
            }
        }
    }

    /// The ring's samples from `start` (absolute), a window long.
    private func copyWindow(start: UInt64, into window: inout [Float]) {
        let back = Int(total - start)
        let first = (ringPos + Self.ringSize - back) % Self.ringSize
        for i in 0 ..< Self.window { window[i] = ring[(first + i) % Self.ringSize] }
    }

    /// A picture from its VIS: the 2 s before (with the VIS) and what follows.
    private func startAuto(mode: SSTVMode, visEnd: UInt64, offset: Float) {
        let startAbs = total - UInt64(ringCount)
        let c = Capture(id: takeID(), manual: false, forced: mode, startAbs: startAbs,
                        target: Int((mode.seconds + 2) * Double(Self.sr)))
        c.offset = offset
        var pre = [Float](repeating: 0, count: ringCount)
        let start = (ringPos + Self.ringSize - ringCount) % Self.ringSize
        for i in 0 ..< ringCount { pre[i] = ring[(start + i) % Self.ringSize] }
        _ = c.append(pre)
        c.startPreview(mode: mode, row0: row0(mode: mode, visEnd: visEnd, startAbs: startAbs))
        current = c
        scanFloor = total
        onEvent(.started(id: c.id, mode: mode, offsetHz: offset))
    }

    private func row0(mode: SSTVMode, visEnd: UInt64, startAbs: UInt64) -> Double {
        let after = sstv_row0_anchor_after_vis(mode.c)
        guard after >= 0, visEnd > startAbs else { return -1 }
        return Double(visEnd - startAbs) + after * Double(Self.sr)
    }

    /// A new VIS over the picture coming in: 3 s after it, its line syncs
    /// must be there (sstv_syncgrid_restart_check); then the split.
    private func checkCandidate() {
        guard let cand = candidate, let cur = current, !cur.manual else { candidate = nil; return }
        let need = cand.visEnd + UInt64(SSTV.restartConfirmSeconds * Double(Self.sr))
        guard total >= need else { return }
        candidate = nil
        let from = max(cur.startAbs, cand.visEnd > UInt64(4 * Self.sr) ? cand.visEnd - UInt64(4 * Self.sr) : 0)
        let a = Int(from - cur.startAbs), b = cur.written
        guard b > a, let curMode = cur.forced else { return }
        var v = sstv_syncgrid_verdict_t()
        let visEndS = Double(cand.visEnd - from) / Double(Self.sr)
        _ = cur.samples.withUnsafeBufferPointer {
            sstv_syncgrid_restart_check($0.baseAddress! + a, b - a, visEndS, SSTV.restartConfirmSeconds,
                                        cand.mode.c, cand.offset, curMode.c, cur.offset, &v)
        }
        guard v.new_ok || v.confirmed else { return }

        // The new picture from 2 s before its VIS end, with what came since.
        let newStart = max(cur.startAbs, cand.visEnd > UInt64(2 * Self.sr) ? cand.visEnd - UInt64(2 * Self.sr) : 0)
        let c = Capture(id: takeID(), manual: false, forced: cand.mode, startAbs: newStart,
                        target: Int((cand.mode.seconds + 2) * Double(Self.sr)))
        c.offset = cand.offset
        _ = c.append(Array(cur.samples[Int(newStart - cur.startAbs) ..< cur.written]))
        c.startPreview(mode: cand.mode, row0: row0(mode: cand.mode, visEnd: cand.visEnd, startAbs: newStart))
        if let o = old { end(o, decode: true) }
        old = cur
        current = c
        scanFloor = total
        onEvent(.restarted(oldID: cur.id, newID: c.id, mode: cand.mode))
    }

    private func preview(_ c: Capture) {
        let rows = c.previewRows(max: 16)
        if !rows.isEmpty { onEvent(.rows(id: c.id, rows: rows)) }
    }

    private func checkEnds() {
        for c in [old, current].compactMap({ $0 }) {
            let lost = c.manual && c.status.state == SSTV_LS_LOST
            let noLock = c.manual && c.forced == nil && !c.locked && Double(c.written) >= Self.detectSeconds * Double(Self.sr)
            guard c.written >= c.target || lost || noLock else { continue }
            guard c === current, !c.manual else { end(c, decode: true); continue }
            // An Auto picture at its end. The next one may already be on
            // its way: its VIS can start before this capture ends (a short
            // pause between pictures; the capture runs a little past the
            // picture). A VIS waiting for its confirmation starts at once
            // (nothing left to split); otherwise the last 2 s are listened
            // to again, with the listening thresholds.
            let cand = candidate
            candidate = nil
            end(c, decode: true, keepListening: true)
            if let cand {
                startNext(cand, after: c)       // a split goes on with OLD PIC
            } else {
                // NEW PIC over first: OLD PIC is the picture again.
                if let o = old {
                    old = nil
                    current = o
                    onEvent(.promoted(id: o.id))
                }
                nextWindowEnd = 0                // scanVIS: from the oldest sample past scanFloor
            }
        }
    }

    /// The VIS that came in the last seconds of `prev`: its picture, from
    /// 2 s before the VIS end, with what came since (from `prev`, then the
    /// ring).
    private func startNext(_ cand: (mode: SSTVMode, visEnd: UInt64, offset: Float), after prev: Capture) {
        let newStart = max(prev.startAbs, cand.visEnd > UInt64(2 * Self.sr) ? cand.visEnd - UInt64(2 * Self.sr) : 0)
        let c = Capture(id: takeID(), manual: false, forced: cand.mode, startAbs: newStart,
                        target: Int((cand.mode.seconds + 2) * Double(Self.sr)))
        c.offset = cand.offset
        _ = c.append(audio(from: newStart, after: prev))
        c.startPreview(mode: cand.mode, row0: row0(mode: cand.mode, visEnd: cand.visEnd, startAbs: newStart))
        current = c
        scanFloor = total
        onEvent(.started(id: c.id, mode: cand.mode, offsetHz: cand.offset))
    }

    /// The audio from `from` (absolute) to now: what `c` captured, then
    /// the ring (it holds the last 2 s, more than one block).
    private func audio(from: UInt64, after c: Capture) -> [Float] {
        let capEnd = c.startAbs + UInt64(c.written)
        var out: [Float] = []
        if from < capEnd, from >= c.startAbs { out = Array(c.samples[Int(from - c.startAbs) ..< c.written]) }
        var p = max(capEnd, from, total - UInt64(ringCount))
        while p < total {
            out.append(ring[(ringPos + Self.ringSize - Int(total - p)) % Self.ringSize])
            p += 1
        }
        return out
    }

    private func endAll(decode: Bool) {
        candidate = nil
        for c in [old, current].compactMap({ $0 }) { end(c, decode: decode) }
    }

    /// The capture is over: off the list, decoded in full on decodeQueue.
    /// Ending the current picture, VIS headers are listened to from now
    /// on, or (`keepListening`) from where the scan already was.
    private func end(_ c: Capture, decode: Bool, keepListening: Bool = false) {
        if old === c { old = nil }
        if current === c {
            current = nil
            if !keepListening { scanFloor = total }
            if c.manual { rxMode = .idle }
        }
        guard decode else { return }
        onEvent(.decoding(id: c.id))
        let denoise = denoiseOn, discardGarbage = discardGarbageOn
        let onEvent = self.onEvent
        decodeQueue.async {
            let image = c.decode(denoise: denoise, discardGarbage: discardGarbage)
            if image == nil, c.manual { onEvent(.noSignal(id: c.id)) }
            onEvent(.finished(id: c.id, image: image))
        }
    }

    // MARK: Capture

    private final class Capture: @unchecked Sendable {
        let id: Int
        let manual: Bool
        /// Auto: the VIS's mode; Manual: the chosen one, or nil (autodetect).
        let forced: SSTVMode?
        var detected: SSTVMode?
        let startAbs: UInt64
        var target: Int
        var offset: Float = 0
        var locked = false
        private(set) var samples: [Float] = []
        var written: Int { samples.count }
        private let ls = UnsafeMutablePointer<sstv_linesync_t>.allocate(capacity: 1)
        private var pv: UnsafeMutablePointer<sstv_preview_t>?

        init(id: Int, manual: Bool, forced: SSTVMode?, startAbs: UInt64, target: Int) {
            self.id = id
            self.manual = manual
            self.forced = forced
            self.startAbs = startAbs
            self.target = target
            samples.reserveCapacity(target)
            sstv_linesync_init(ls, forced?.c ?? SSTV_MODE_UNKNOWN)
        }

        deinit {
            ls.deallocate()
            pv?.deallocate()
        }

        var mode: SSTVMode? { forced ?? detected }
        var status: sstv_ls_status_t { ls.pointee.st }

        /// Adds up to the target; returns how many were taken.
        func append(_ x: [Float]) -> Int {
            let n = min(x.count, max(target - samples.count, 0))
            guard n > 0 else { return 0 }
            let start = samples.count
            samples.append(contentsOf: x[0 ..< n])
            samples.withUnsafeBufferPointer { sstv_linesync_process(ls, $0.baseAddress! + start, n) }
            return n
        }

        func startPreview(mode: SSTVMode, row0: Double) {
            guard sstv_row_width(mode.c) > 0 else { return }
            let p = pv ?? UnsafeMutablePointer<sstv_preview_t>.allocate(capacity: 1)
            sstv_preview_init(p, mode.c, row0)
            pv = p
        }

        func previewRows(max: Int) -> [SSTVRow] {
            guard let pv else { return [] }
            var out: [SSTVRow] = []
            var st = status
            let width = Int(sstv_row_width(pv.pointee.mode))
            for _ in 0 ..< max {
                guard !sstv_preview_done(pv) else { break }
                var a = 0, b = 0
                guard sstv_preview_need(pv, samples.count, &st, &a, &b) else { break }
                // a == b == 0: the second row of a two-row line (Robot 24,
                // PD, M3/M4, S3/S4), a copy of the first: no samples.
                let pair = a == 0 && b == 0
                guard pair || (a >= 0 && b <= samples.count && b > a) else { break }
                var row = [UInt8](repeating: 0, count: width * 3)
                let r = samples.withUnsafeBufferPointer { s in
                    row.withUnsafeMutableBufferPointer { sstv_preview_render(pv, s.baseAddress! + a, $0.baseAddress) }
                }
                if r >= 0 { out.append(SSTVRow(index: Int(r), rgb: row)) }
            }
            return out
        }

        /// The final picture, as the firmware's decode threads make it.
        func decode(denoise: SSTVDenoise, discardGarbage: Bool) -> SSTVImage? {
            var rgb = [UInt8](repeating: 0, count: Int(SSTV_MAX_W) * Int(SSTV_MAX_H) * 3)
            var info = sstv_info_t()
            var rows: Int32 = 0
            var decodeMode = mode
            samples.withUnsafeBufferPointer { s in
                rgb.withUnsafeMutableBufferPointer { out in
                    if manual {
                        // Mode checked on the whole capture, as the firmware.
                        var evidence = 0
                        let prefer = forced?.c ?? (locked ? (detected?.c ?? SSTV_MODE_UNKNOWN) : SSTV_MODE_UNKNOWN)
                        let cls = sstv_linesync_classify(s.baseAddress, s.count, prefer, &evidence)
                        if forced == nil, cls != SSTV_MODE_UNKNOWN { decodeMode = SSTVMode(cls) }
                        guard let m = decodeMode else { rows = -1; return }
                        rows = sstv_decode_cont_samples(s.baseAddress, s.count, m.c, out.baseAddress, &info)
                    } else if let m = decodeMode {
                        rows = sstv_decode_samples(s.baseAddress, s.count, m.c, out.baseAddress, &info)
                    }
                }
            }
            guard rows > 0, let m = decodeMode else { return nil }
            let w = info.width > 0 ? Int(info.width) : m.width
            let h = info.height > 0 ? Int(info.height) : m.height
            var image = Array(rgb[0 ..< w * h * 3])
            // As the firmware: the model on the picture as decoded, the
            // garbage not denoised.
            let p = SSTVQuality.garbageProbability(rgb: image, width: w, height: h)
            let garbage = discardGarbage && (p ?? 0) >= SSTV.garbageThreshold
            let decoded = image
            var by = SSTVDenoise.off
            if denoise != .off, !garbage {
                by = SSTV.denoise(&image, width: w, rows: min(Int(rows), h), mode: denoise)
            }
            return SSTVImage(width: w, height: h, rgb: image, original: by == .off ? nil : decoded,
                             denoisedBy: by, mode: m, rows: Int(rows), time: Date(),
                             garbageProbability: p, isGarbage: garbage)
        }
    }
}

/// SSTV transmit audio with the firmware's encoder (encoder.c), from a
/// picture of any size (scaled to the mode, as the radio scales its PNGs):
/// VIS header and picture, at the radio's audio rate, peak 0.75.
public enum SSTVEncoder {
    private static let lock = NSLock()

    /// nil for a mode the encoder does not have, or a picture too small.
    public static func encode(rgb: [UInt8], width: Int, height: Int, mode: SSTVMode,
                              sampleRate: Int = 16_000) -> [Int16]? {
        guard width > 0, height > 0, rgb.count >= width * height * 3 else { return nil }
        return lock.withLock {
            rgb.withUnsafeBufferPointer { src -> [Int16]? in
                sstv_encode_set_source(src.baseAddress, Int32(width), Int32(height))
                defer { sstv_encode_set_source(nil, 0, 0) }
                var out: UnsafeMutablePointer<Int16>?
                var count = 0
                let rate = UInt32(sampleRate)
                let rc: Int32
                switch mode.c {
                case SSTV_MODE_ROBOT8_BW: rc = sstv_encode_robot8_png_pcm("", rate, &out, &count)
                case SSTV_MODE_ROBOT36: rc = sstv_encode_robot36_png_pcm("", rate, &out, &count)
                case SSTV_MODE_ROBOT72: rc = sstv_encode_robot72_png_pcm("", rate, &out, &count)
                case SSTV_MODE_MARTIN_M1: rc = sstv_encode_martin_m1_png_pcm("", rate, &out, &count)
                case SSTV_MODE_MARTIN_M2: rc = sstv_encode_martin_m2_png_pcm("", rate, &out, &count)
                case SSTV_MODE_SCOTTIE_S1: rc = sstv_encode_scottie_s1_png_pcm("", rate, &out, &count)
                case SSTV_MODE_SCOTTIE_S2: rc = sstv_encode_scottie_s2_png_pcm("", rate, &out, &count)
                default: return nil
                }
                guard rc == 0, let out, count > 0 else { free(out); return nil }
                defer { free(out) }
                return Array(UnsafeBufferPointer(start: out, count: count))
            }
        }
    }

    /// Seconds on the air for a mode (VIS and picture).
    public static func seconds(_ mode: SSTVMode) -> Double {
        switch mode.c {
        case SSTV_MODE_ROBOT8_BW: return 8.6
        case SSTV_MODE_ROBOT36: return 36.9
        case SSTV_MODE_ROBOT72: return 72.9
        case SSTV_MODE_MARTIN_M1: return 114.9
        case SSTV_MODE_MARTIN_M2: return 59.0
        case SSTV_MODE_SCOTTIE_S1: return 110.6
        case SSTV_MODE_SCOTTIE_S2: return 71.9
        default: return mode.seconds
        }
    }
}
