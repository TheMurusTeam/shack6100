import Foundation
import WEFAXLib

/// Radio fax (WEFAX, 120 lines per minute, IOC 576), receive only, with the
/// 1KO125 firmware's decoder (WEFAXLib). Audio centre 1500 Hz: black at
/// 1075 Hz, white at 1925 Hz; the dial goes 1.5 kHz below the station.
public enum WEFAX {
    public static let width = Int(WEFAX_WIDTH)
    public static let centerHz = Int(WEFAX_CENTER_HZ)
    public static let shiftHz = Int(WEFAX_SHIFT_HZ)
    public static let blackHz = centerHz - shiftHz / 2
    public static let whiteHz = centerHz + shiftHz / 2
    public static let decoderRate = Int(WEFAX_SAMPLE_RATE)

    /// The dial for a station's assigned frequency (USB).
    public static func dialHz(station hz: Int) -> Int { hz - centerHz }

    /// Tilt as on the radio: 1/1000 pixel per row of its 750-pixel preview.
    /// Shift in fax pixels of fax row `row` (counted from the first).
    public static func tiltShift(row: Int, tilt: Int) -> Int {
        Int((Int64(row) * Int64(tilt) * 750) / (1000 * Int64(width)))
    }

    /// The radio's Tilt for a slant measured by the decoder (pixels per
    /// fax row), rounded to 10, within ±400 (dialog_wefax_slant.inc).
    public static func tilt(slant px: Float) -> Int {
        let k = -1000 * Float(width) / 750
        let t = px * k
        let tilt = Int(t >= 0 ? t / 10 + 0.5 : t / 10 - 0.5) * 10
        return min(max(tilt, -400), 400)
    }

    /// The largest difference (Tilt units) a measurement with standard
    /// error `se` may have from the station's memory and still agree with it.
    public static func tiltTolerance(se: Float) -> Float {
        max(3 * se * 1000 * Float(width) / 750, 70)
    }
}

public enum WEFAXMode: Sendable, Equatable {
    case idle, manual, auto

    var c: wefax_mode_t {
        switch self {
        case .idle: return WEFAX_MODE_IDLE
        case .manual: return WEFAX_MODE_CONT
        case .auto: return WEFAX_MODE_AUTO
        }
    }
}

/// What the decoder has to say since the last look (Auto RX).
public struct WEFAXStatus: Sendable, Equatable {
    public var mode: WEFAXMode
    /// Counts the start tones heard: a new one starts (or restarts) a fax.
    public var startGeneration: UInt32
    /// The fax is real (start tone, phasing, then black rows): its rows
    /// are given out from here.
    public var faxConfirmed: Bool
    /// The stop tone: the fax is over.
    public var stopDetected: Bool
}

/// The decoder fed with the radio's audio (any rate: resampled to 12 kHz).
/// Rows of 1809 pixels (0 black … 255 white) go to `onRows`, on the audio
/// thread; in Auto RX only once the fax is confirmed.
public final class WEFAXReceiver: @unchecked Sendable {
    private let lock = NSLock()
    private var decoder: OpaquePointer?
    private var resampler: Resampler
    private var pending: [[UInt8]] = []
    private let onRows: @Sendable ([[UInt8]]) -> Void

    public init(sampleRate: Int = 16_000, onRows: @escaping @Sendable ([[UInt8]]) -> Void) {
        self.onRows = onRows
        resampler = Resampler(from: sampleRate, to: WEFAX.decoderRate)
        decoder = wefax_decoder_create()
        let context = Unmanaged.passUnretained(self).toOpaque()
        wefax_decoder_set_row_callback(decoder, { row, width, _, user in
            guard let row, let user, width == WEFAX_WIDTH else { return }
            let me = Unmanaged<WEFAXReceiver>.fromOpaque(user).takeUnretainedValue()
            me.row(Array(UnsafeBufferPointer(start: row, count: Int(width))))
        }, context)
    }

    deinit {
        if let decoder { wefax_decoder_destroy(decoder) }
    }

    /// Called inside `process`, under the lock.
    private func row(_ r: [UInt8]) {
        if wefax_decoder_get_mode(decoder) == WEFAX_MODE_AUTO, !wefax_decoder_auto_fax_confirmed(decoder) { return }
        pending.append(r)
    }

    public func process(_ samples: [Int16]) {
        let rows: [[UInt8]] = lock.withLock {
            guard let decoder else { return [] }
            let x = resampler.process(samples)
            x.withUnsafeBufferPointer { wefax_decoder_process(decoder, $0.baseAddress, UInt32($0.count)) }
            let r = pending
            pending.removeAll(keepingCapacity: true)
            return r
        }
        if !rows.isEmpty { onRows(rows) }
    }

    /// Idle, Manual RX or Auto RX. Setting the same mode again starts it
    /// over (Auto RX: waits for the next start tone).
    public var mode: WEFAXMode {
        get {
            lock.withLock {
                switch wefax_decoder_get_mode(decoder) {
                case WEFAX_MODE_CONT: return .manual
                case WEFAX_MODE_AUTO: return .auto
                default: return .idle
                }
            }
        }
        set { lock.withLock { wefax_decoder_set_mode(decoder, newValue.c) } }
    }

    /// The demodulator made for selective fading (Classic) or the phase
    /// discriminator (off).
    public var denoise: Bool {
        get { lock.withLock { wefax_decoder_get_denoise(decoder) } }
        set { lock.withLock { wefax_decoder_set_denoise(decoder, newValue) } }
    }

    public var status: WEFAXStatus {
        lock.withLock {
            let m: WEFAXMode
            switch wefax_decoder_get_mode(decoder) {
            case WEFAX_MODE_CONT: m = .manual
            case WEFAX_MODE_AUTO: m = .auto
            default: m = .idle
            }
            return WEFAXStatus(mode: m,
                               startGeneration: wefax_decoder_auto_start_generation(decoder),
                               faxConfirmed: wefax_decoder_auto_fax_confirmed(decoder),
                               stopDetected: wefax_decoder_auto_stop_detected(decoder))
        }
    }

    /// The slant measured on the phasing of the current Auto RX fax
    /// (pixels per row, standard error), once per fax.
    public func takeSlant() -> (px: Float, se: Float)? {
        lock.withLock {
            var px: Float = 0, se: Float = 0
            return wefax_decoder_slant_take(decoder, &px, &se) ? (px, se) : nil
        }
    }
}

/// A broadcast of a WEFAX station's schedule.
public struct WEFAXBroadcast: Sendable, Equatable {
    /// UTC, minutes from midnight (0 … 1439).
    public let minute: Int
    public let text: String

    public init(minute: Int, text: String) {
        self.minute = minute
        self.text = text
    }

    /// "17:36".
    public var time: String { String(format: "%02d:%02d", minute / 60, minute % 60) }

    /// Minutes until it starts (0 … 1439), as wefax_db_wait.
    public func wait(now: Int) -> Int {
        let d = minute - now
        return d < 0 ? d + 1440 : d
    }

    /// "now", "in 12 min", "in 1h05", as the radio writes it.
    public static func waitText(_ wait: Int) -> String {
        if wait == 0 { return "now" }
        if wait < 60 { return "in \(wait) min" }
        return String(format: "in %dh%02d", wait / 60, wait % 60)
    }

    /// The next broadcast at or after `now` (UTC minutes), going round
    /// midnight, as wefax_db_next.
    public static func next(in schedule: [WEFAXBroadcast], now: Int) -> Int? {
        guard !schedule.isEmpty else { return nil }
        return schedule.firstIndex { $0.minute >= now } ?? 0
    }

    /// Minutes from midnight UTC of `date`.
    public static func utcMinute(_ date: Date) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}

/// A frequency of a WEFAX station, as the radio lists them
/// (wefax_stations.txt), with what is broadcast on it.
public struct WEFAXFrequency: Sendable, Equatable {
    public let country: String
    public let place: String
    public let call: String
    public let note: String
    /// Assigned frequency (Hz).
    public let hz: Int
    /// The broadcasts of the groups this frequency belongs to, by time
    /// (wefax_db_schedule).
    public let schedule: [WEFAXBroadcast]

    /// "COUNTRY|Place": the key of the Tilt memory, as on the radio.
    public var stationKey: String { "\(country)|\(place)" }
}

public enum WEFAXStations {
    /// One entry per frequency, in the file's order. The file:
    /// S|COUNTRY|Place|CALL|kHz[:CALL] …|note   a station and its frequencies
    /// G|kHz kHz …                               a group of its frequencies
    /// E|HHMM|text                               a broadcast of the last group
    public static func parse(_ text: String) -> [WEFAXFrequency] {
        struct Station {
            var fields: [String]
            var freqs: [(hz: Int, call: String?)] = []
            var groups: [Set<Int>] = []
            var entries: [(group: Int, b: WEFAXBroadcast)] = []
        }
        var stations: [Station] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 2, f[0].count == 1 else { continue }
            switch f[0] {
            case "S" where f.count >= 5:
                var s = Station(fields: f)
                for tok in f[4].split(separator: " ") {
                    let parts = tok.split(separator: ":", maxSplits: 1).map(String.init)
                    guard let hz = khz(parts[0]) else { continue }
                    s.freqs.append((hz, parts.count > 1 ? parts[1] : nil))
                }
                stations.append(s)
            case "G" where !stations.isEmpty:
                stations[stations.count - 1].groups.append(Set(f[1].split(separator: " ").compactMap { khz(String($0)) }))
            case "E" where f.count >= 3 && !stations.isEmpty && !stations[stations.count - 1].groups.isEmpty:
                guard let t = Int(f[1]), t >= 0, t <= 2359, t % 100 <= 59 else { continue }
                let g = stations[stations.count - 1].groups.count - 1
                stations[stations.count - 1].entries.append((g, WEFAXBroadcast(minute: t / 100 * 60 + t % 100, text: f[2])))
            default:
                continue
            }
        }
        var out: [WEFAXFrequency] = []
        for s in stations {
            let f = s.fields
            for (hz, call) in s.freqs {
                let groups = Set(s.groups.indices.filter { s.groups[$0].contains(hz) })
                var sched = s.entries.filter { groups.contains($0.group) }.map(\.b)
                sched.sort { $0.minute != $1.minute ? $0.minute < $1.minute : $0.text < $1.text }
                // The same broadcast listed by two groups of the frequency.
                var unique: [WEFAXBroadcast] = []
                for b in sched where unique.last != b { unique.append(b) }
                out.append(WEFAXFrequency(country: f[1], place: f[2], call: call ?? f[3],
                                          note: f.count >= 6 ? f[5] : "", hz: hz, schedule: unique))
            }
        }
        return out
    }

    private static func khz(_ s: String) -> Int? {
        Double(s).map { Int(($0 * 1000).rounded()) }
    }
}
