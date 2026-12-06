import Foundation
import X6100Kit

/// The channels (CHANNELS) and the EiBi schedule, for the whole app.
///
/// Channels: ~/Library/Application Support/X6100/channels.json, the radio's
/// format; the first time, the list in the app (default_channels.json).
/// Schedule: Application Support/X6100/broadcast.csv if there, else the one
/// in the app (EiBi, the 1KO125 firmware's copy); read once, in the
/// background.
@MainActor
public final class ChannelLibrary {
    public static let shared = ChannelLibrary()

    /// Posted when the channels change.
    public static let didChange = Notification.Name("ChannelLibraryDidChange")
    /// Posted when the schedule has been read.
    public static let scheduleDidLoad = Notification.Name("ChannelLibraryScheduleDidLoad")

    public private(set) var channels: [Channel] = []
    public private(set) var schedule: BroadcastSchedule?

    public static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("X6100")
    }

    public static var channelsURL: URL { folder.appendingPathComponent("channels.json") }

    private init() {
        if let data = try? Data(contentsOf: Self.channelsURL), let list = try? ChannelFile.decode(data) {
            channels = list
        } else if let url = Bundle.main.url(forResource: "default_channels", withExtension: "json"),
                  let data = try? Data(contentsOf: url), let list = try? ChannelFile.decode(data) {
            channels = list
        }
        loadSchedule()
    }

    private func loadSchedule() {
        let own = Self.folder.appendingPathComponent("broadcast.csv")
        let url = FileManager.default.fileExists(atPath: own.path) ? own
            : Bundle.main.url(forResource: "broadcast", withExtension: "csv")
        guard let url else { return }
        Task.detached(priority: .utility) {
            let s = BroadcastSchedule(url: url)
            await MainActor.run {
                ChannelLibrary.shared.schedule = s
                NotificationCenter.default.post(name: ChannelLibrary.scheduleDidLoad, object: nil)
            }
        }
    }

    public func set(_ list: [Channel]) {
        channels = Array(list.prefix(ChannelFile.maxChannels))
        save()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let tmp = Self.channelsURL.appendingPathExtension("tmp")
        do {
            try ChannelFile.encode(channels).write(to: tmp, options: .atomic)
            _ = try FileManager.default.replaceItemAt(Self.channelsURL, withItemAt: tmp)
        } catch {
            try? ChannelFile.encode(channels).write(to: Self.channelsURL, options: .atomic)
        }
    }

    // MARK: Names

    /// The channel on `hz` (±500 Hz), the nearest.
    public func channel(at hz: Int, tolerance: Int = 500) -> Channel? {
        channels.filter { abs($0.frequency - hz) <= tolerance }
            .min { abs($0.frequency - hz) < abs($1.frequency - hz) }
    }

    /// The stations on the air on `hz` (±2 kHz, as the radio's Broadcast
    /// Info), the nearest first.
    public func stations(at hz: Int) -> [BroadcastSchedule.Station] {
        schedule?.onAir(at: hz) ?? []
    }

    // MARK: Tuning

    /// Tunes to a channel: frequency, mode, AGC, PRE and ATT; in a digital
    /// app (RTTY) the frequency only, the app keeps its mode and filter.
    public func tune(_ c: Channel, radio: Radio, frequencyOnly: Bool) {
        radio.setFrequency(c.frequency)
        guard !frequencyOnly else { return }
        if radio.mode != c.mode { radio.setMode(c.mode) }
        if radio.canSetAGC, radio.agc != c.agc { radio.setAGC(c.agc) }
        if radio.functions[.preamp] != c.preamp { radio.setFunction(.preamp, on: c.preamp) }
        if radio.attenuator != c.attenuator { radio.setAttenuator(c.attenuator) }
    }
}
