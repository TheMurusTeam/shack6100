#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// FT8, FT4 and FT2: the same 77-bit messages in fixed time slots,
/// differing in speed. FT2 (IU8LMC, 2026) is FT4 at twice the speed.
/// Values as in the 1KO125 firmware (dialog_ft8.c, ft8/ft2.h).
public enum FTxProtocol: Int, CaseIterable, Sendable {
    case ft8, ft4, ft2

    public var name: String {
        switch self {
        case .ft8: return "FT8"
        case .ft4: return "FT4"
        case .ft2: return "FT2"
        }
    }

    /// Length of a receive or transmit slot (s).
    public var slotSeconds: Double {
        switch self {
        case .ft8: return 15
        case .ft4: return 7.5
        case .ft2: return 3.75
        }
    }

    /// Width of the signal on the air (Hz): the TX marker.
    public var signalWidthHz: Int {
        switch self {
        case .ft8: return 50
        case .ft4: return 83
        case .ft2: return 167
        }
    }

    /// Where `time` (seconds since 1970, UTC) is in the slots: seconds into
    /// the current one, and whether that slot is an odd one (the second,
    /// fourth… of the minute).
    public func slot(at time: Double) -> (secondsInto: Double, isOdd: Bool) {
        let inMinute = time.truncatingRemainder(dividingBy: 60)
        let index = Int(inMinute / slotSeconds)
        return (inMinute - Double(index) * slotSeconds, index % 2 == 1)
    }

    /// Start (seconds since 1970) of the slot `time` is in.
    public func slotStart(at time: Double) -> Double {
        (time / slotSeconds).rounded(.down) * slotSeconds
    }
}

/// A band's dial frequency for one protocol (USB-D).
public struct FTxBand: Equatable, Sendable {
    public let name: String
    public let dialHz: Int

    public init(name: String, dialHz: Int) {
        self.name = name
        self.dialHz = dialHz
    }
}

public enum FTx {
    /// The radio's receive filter while FTx is open: a little wider than
    /// the window shown, so its roll-off stays outside.
    public static let filter = FilterEdges(low: 100, high: 3100)
    /// The audio window shown and decoded (Hz).
    public static let shownLow = 200
    public static let shownHigh = 3000
    /// Default TX audio frequency (lowest tone, Hz).
    public static let defaultTXHz = 1500

    /// The dial frequencies of the firmware (sql/digital_modes.csv, FT2
    /// from migrations 5 and 6).
    public static func bands(for p: FTxProtocol) -> [FTxBand] {
        switch p {
        case .ft8:
            return [("160m", 1_840_000), ("80m", 3_573_000), ("60m", 5_357_000), ("40m", 7_074_000),
                    ("30m", 10_136_000), ("20m", 14_074_000), ("17m", 18_100_000), ("15m", 21_074_000),
                    ("12m", 24_915_000), ("10m", 28_074_000), ("6m", 50_313_000)].map(FTxBand.init)
        case .ft4:
            return [("80m", 3_575_000), ("40m", 7_047_500), ("30m", 10_140_000), ("20m", 14_080_000),
                    ("17m", 18_104_000), ("15m", 21_140_000), ("12m", 24_919_000), ("10m", 28_180_000),
                    ("6m", 50_318_000)].map(FTxBand.init)
        case .ft2:
            return [("160m", 1_843_000), ("80m", 3_578_000), ("60m", 5_360_000), ("40m", 7_052_000),
                    ("30m", 10_144_000), ("20m", 14_084_000), ("17m", 18_108_000), ("15m", 21_144_000),
                    ("12m", 24_923_000), ("10m", 28_184_000), ("6m", 50_316_000)].map(FTxBand.init)
        }
    }

    /// The band of `p` closest to `hz` (nil: none within 1 MHz).
    public static func closestBand(to hz: Int, for p: FTxProtocol) -> FTxBand? {
        bands(for: p).min { abs($0.dialHz - hz) < abs($1.dialHz - hz) }
            .flatMap { abs($0.dialHz - hz) <= 1_000_000 ? $0 : nil }
    }

    /// TX audio frequency kept inside the window for a protocol.
    public static func clampTX(_ hz: Int, for p: FTxProtocol) -> Int {
        min(max(hz, shownLow), shownHigh - p.signalWidthHz)
    }
}
