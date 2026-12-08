import Foundation

/// The usual SSTV calling frequencies (dial, kHz), for the footer's band
/// popup. SSTV is LSB-D on 80 and 40 m, USB-D above (RadioSettingsSession.Profile.sstv):
/// choosing one only tunes.
public enum SSTVFrequencies {
    public struct Entry: Equatable, Sendable {
        public let hz: Int
        public let band: String

        /// "14230 kHz  20m"
        public var title: String { "\(hz / 1000) kHz  \(band)" }
    }

    public static let all: [Entry] = [
        Entry(hz: 3_733_000, band: "80m"),
        Entry(hz: 7_165_000, band: "40m"),
        Entry(hz: 14_230_000, band: "20m"),
        Entry(hz: 14_233_000, band: "20m"),
        Entry(hz: 21_340_000, band: "15m"),
        Entry(hz: 28_680_000, band: "10m"),
    ]

    /// The entry the dial is on (within 500 Hz), if any.
    public static func entry(at hz: Int?) -> Entry? {
        guard let hz else { return nil }
        return all.first { abs($0.hz - hz) <= 500 }
    }
}
