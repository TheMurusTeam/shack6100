import Foundation
import X6100Kit

/// A received DSC call with what the app adds: reply links. Codable: kept
/// on disk by DSCArchive.
public struct DSCEntry: Sendable, Codable {
    public var call: DSCCall
    /// Number of the call this one acknowledges, and of its acknowledgement.
    public var replyTo: Int?
    public var answeredBy: Int?

    public init(call: DSCCall, replyTo: Int? = nil, answeredBy: Int? = nil) {
        self.call = call
        self.replyTo = replyTo
        self.answeredBy = answeredBy
    }
}

/// Which calls are shown, as the radio's filter button. Distress and
/// urgency calls pass every filter.
public enum DSCCallFilter: Int, CaseIterable, Sendable {
    case all, ignoreUnknown, verified, emergency

    public var title: String {
        switch self {
        case .all: return "Show all calls"
        case .ignoreUnknown: return "Ignore unknown"
        case .verified: return "Show only verified"
        case .emergency: return "Show only emergency"
        }
    }

    public func passes(_ c: DSCCall) -> Bool {
        let emergency = c.category == .distress || c.category == .urgency
        switch self {
        case .all: return true
        case .ignoreUnknown:
            // Unknown category, or a station whose MMSI was only partly received.
            func incomplete(_ k: DSCCall.Kind, _ id: String) -> Bool {
                k != .allShips && k != .area && (id.isEmpty || id.contains("?"))
            }
            return emergency || (c.category != .unknown && !incomplete(c.fromKind, c.fromID) && !incomplete(c.toKind, c.toID))
        case .verified: return emergency || c.isVerified
        case .emergency: return emergency
        }
    }
}

/// The DSC app without its views (listening only), for the iPad (the
/// Mac's DSCContextViewController still has its own copy): the decoder
/// (the 1KO125 firmware's, X6100Kit DSCLib), the channel, the calls with
/// their reply links, the filter.
///
/// While it runs the radio is in USB-D with DSP off and a 400–1600 Hz
/// filter, the dial 1 kHz below the channel (tones at 915 and 1085 Hz,
/// marked on the spectrum), scope zoom 4×. `stop()` puts everything back.
@MainActor
public final class DSCSession: RadioObserver {
    public static let radioMode = OperatingMode.usbData
    public static let scopeZoom = 4
    /// Receive filter: the tones (915 and 1085 Hz, ±50 Hz of tuning error,
    /// the 100 Bd keying) need about 800–1200 Hz; 400–1600 leaves room for
    /// the filter's slopes and keeps strong signals nearby out of the AGC.
    public static let filter = FilterEdges(low: 400, high: 1600)
    /// Acknowledgements are linked to calls up to this old (s).
    public static let replyWindow = 30.0 * 60
    static let maxEntries = 500

    private var model: AppModel { .shared }
    private var radio: Radio { model.radio }

    /// A call arrived (it is first in `entries`).
    public var onAdded: ((DSCEntry) -> Void)?
    /// A call changed (a reply link).
    public var onUpdated: ((DSCEntry) -> Void)?
    /// The channel changed, or the radio was tuned elsewhere.
    public var onChannel: (() -> Void)?

    /// The calls, newest first; kept while another app is shown, until quitting.
    public private(set) var entries: [DSCEntry] = DSCSession.saved
    private static var saved: [DSCEntry] = []
    public private(set) var channelHz: Int
    public var callFilter: DSCCallFilter {
        didSet { UserDefaults.standard.set(callFilter.rawValue, forKey: Key.filter) }
    }

    private var receiver: DSCReceiver?
    private var zoomBefore: Int?
    private var running = false

    private enum Key {
        static let channel = "DSCChannel"
        static let filter = "DSCFilter"
    }

    public init() {
        let saved = UserDefaults.standard.integer(forKey: Key.channel)
        let all = DSCChannels.groups.flatMap { $0.channels.map(\.hz) }
        channelHz = all.contains(saved) ? saved : 8_414_500
        callFilter = DSCCallFilter(rawValue: UserDefaults.standard.integer(forKey: Key.filter)) ?? .all
    }

    /// Whether the radio is on the channel's dial frequency.
    public var isOnChannel: Bool { radio.frequency == DSCChannels.dialHz(channel: channelHz) }

    // MARK: Start and stop

    /// `database`: the ships list (dsc_ships.bin), opened off the main thread.
    public func start(database: String?) {
        guard !running else { return }
        running = true
        if let path = database {
            DispatchQueue.global(qos: .utility).async { DSCStations.openDatabase(path: path) }
        }
        let ref = WeakRef(self)
        let receiver = DSCReceiver { call in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { ref.value?.received(call) }
            }
        }
        receiver.channelHz = channelHz
        receiver.nextNumber = (entries.map(\.call.id).max() ?? 0) + 1
        self.receiver = receiver
        radio.audio.setSink { samples in
            receiver.process(samples, time: Date().timeIntervalSince1970)
        }
        radio.addObserver(self)
        model.session.enter(mode: Self.radioMode, filter: Self.filter)
        zoomBefore = radio.scopeZoom
        radio.setScopeZoom(Self.scopeZoom)
        tune()
    }

    public func stop() {
        guard running else { return }
        running = false
        radio.audio.setSink(nil)
        radio.removeObserver(self)
        Self.saved = Array(entries.prefix(Self.maxEntries))
        model.scopeMarkers = []
        if let z = zoomBefore, z != Self.scopeZoom { radio.setScopeZoom(z) }
        model.session.exit()
    }

    // MARK: Channel

    public func setChannel(_ hz: Int) {
        guard hz > 0, hz != channelHz else { return }
        receiver?.flush()
        channelHz = hz
        receiver?.channelHz = hz
        UserDefaults.standard.set(hz, forKey: Key.channel)
        tune()
    }

    private func tune() {
        let dial = DSCChannels.dialHz(channel: channelHz)
        if radio.frequency != dial { radio.setFrequency(dial) }
        let half = Int(DSCReceiver.shift / 2)
        model.scopeMarkers = [channelHz - half, channelHz + half]
        onChannel?()
    }

    public func clear() {
        entries = []
        Self.saved = []
    }

    // MARK: Calls

    private func received(_ call: DSCCall) {
        guard running else { return }
        var e = DSCEntry(call: call)
        // An acknowledgement (EOS 122): the call it answers, the latest from
        // its destination to its sender in the last 30 minutes.
        if call.endOfSequence == 122 {
            for (i, o) in entries.enumerated() where call.time - o.call.time <= Self.replyWindow {
                guard o.answeredBy == nil, o.call.endOfSequence != 122,
                      Self.idMatch(o.call.fromID, call.toID), Self.idMatch(o.call.toID, call.fromID) else { continue }
                entries[i].answeredBy = call.id
                e.replyTo = o.call.id
                onUpdated?(entries[i])
                break
            }
        }
        entries.insert(e, at: 0)
        if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
        onAdded?(e)
    }

    /// Two MMSIs that may be the same ('?': an unreadable digit).
    public static func idMatch(_ a: String, _ b: String) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        let unknown: Character = "?"
        for (x, y) in zip(a, b) where x != y && x != unknown && y != unknown { return false }
        return true
    }

    // MARK: RadioObserver

    public func radioDidUpdateFrequency(_ radio: Radio) {
        onChannel?()
    }
}
