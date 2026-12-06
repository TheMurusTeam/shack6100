import Foundation
import X6100Kit

/// The options of "Scan AM Broadcast", kept in the preferences. The
/// defaults find the most stations: every channel of the band, the longest
/// wait, the weakest carrier and modulation (more false stops than the
/// radio's 0.7 s, 10 dB, 4 dB).
public struct BroadcastScanOptions: Equatable, Sendable {
    public var channels: BroadcastScan.Channels
    /// Seconds after moving the dial before the spectrum is measured.
    public var wait: Double
    /// dB a carrier stands over the noise.
    public var level: Double
    /// dB its modulation (the weaker side) stands over the noise.
    public var audio: Double

    public init(channels: BroadcastScan.Channels, wait: Double, level: Double, audio: Double) {
        self.channels = channels
        self.wait = wait
        self.level = level
        self.audio = audio
    }

    public static let defaults = BroadcastScanOptions(channels: .all, wait: 2.0, level: 6, audio: 2)

    public static let channelChoices: [(BroadcastScan.Channels, String)] = [
        (.all, "All channels"), (.schedule, "EiBi schedule"), (.onAir, "On the air now (EiBi)"),
    ]
    public static let waits = [0.7, 1.0, 1.5, 2.0]
    public static let levels = [6.0, 8, 10, 12, 15]
    public static let audios = [2.0, 3, 4, 6]

    private enum Key {
        static let channels = "BroadcastScanChannels"
        static let wait = "BroadcastScanWait"
        static let level = "BroadcastScanLevel"
        static let audio = "BroadcastScanAudio"
    }

    /// The options in the preferences (the defaults the first time).
    public static var saved: BroadcastScanOptions {
        get {
            let d = UserDefaults.standard
            let def = defaults
            return BroadcastScanOptions(
                channels: (d.object(forKey: Key.channels) as? Int).flatMap(BroadcastScan.Channels.init) ?? def.channels,
                wait: d.object(forKey: Key.wait) as? Double ?? def.wait,
                level: d.object(forKey: Key.level) as? Double ?? def.level,
                audio: d.object(forKey: Key.audio) as? Double ?? def.audio)
        }
        set {
            let d = UserDefaults.standard
            d.set(newValue.channels.rawValue, forKey: Key.channels)
            d.set(newValue.wait, forKey: Key.wait)
            d.set(newValue.level, forKey: Key.level)
            d.set(newValue.audio, forKey: Key.audio)
        }
    }

    /// Into the scan (it reads them as it goes: a change counts from the
    /// next span).
    public func apply(to scan: BroadcastScan) {
        scan.channels = channels
        scan.wait = wait
        scan.level = level
        scan.audio = audio
    }
}

extension ChannelLibrary {
    /// The name the radio gives a new channel: "Channel N", N the number it
    /// will have in the list (the next one free if that name is taken).
    public func newChannelName() -> String {
        let names = Set(channels.map(\.name))
        var n = channels.count + 1
        while names.contains("Channel \(n)") { n += 1 }
        return "Channel \(n)"
    }

    /// Adds a channel at the end of the list; false if the list is full.
    @discardableResult
    public func add(_ c: Channel) -> Bool {
        guard channels.count < ChannelFile.maxChannels else { return false }
        set(channels + [c])
        return true
    }
}
