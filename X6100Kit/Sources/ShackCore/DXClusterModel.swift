import Foundation
import X6100Kit

// Like DXClusterClient, only where the Network framework is (Mac, iPad).
#if canImport(Network)

/// DX Cluster spots for the waterfall: up to three telnet feeds (a
/// cluster node, the RBN for CW/RTTY, the RBN for FT8), logged in with the
/// station's callsign (7E 03), merged in one store of the last minutes.
/// One for the whole app; the options are in the Voice panel.
@MainActor
public final class DXClusterModel: RadioObserver {
    public static let shared = DXClusterModel()

    /// The spots changed (new, moved, expired, cleared).
    public static let spotsChanged = Notification.Name("X6100DXSpotsChanged")
    /// A feed's state or the options changed.
    public static let stateChanged = Notification.Name("X6100DXClusterStateChanged")

    public enum Feed: CaseIterable, Sendable {
        case cluster, rbnCW, rbnDigital
    }

    public private(set) var store = DXSpotStore()
    private var clients: [Feed: DXClusterClient] = [:]
    public private(set) var states: [Feed: String] = [:]
    private var started = false
    private var pruneTimer: Timer?
    private var pendingNotify = false

    private enum Key {
        static let nodes = "DXClusterNodes"
        static let node = "DXClusterNode"
        static let show = "DXClusterShow"
        static let cluster = "DXClusterUseCluster"
        static let rbnCW = "DXClusterUseRBNCW"
        static let rbnDigital = "DXClusterUseRBNDigital"
        static let age = "DXClusterMaxAgeMinutes"
    }

    private let defaults = UserDefaults.standard
    private var radio: Radio { AppModel.shared.radio }

    private init() {
        store.maxAge = TimeInterval(maxAgeMinutes * 60)
    }

    /// Once, when the main window is built.
    public func start() {
        guard !started else { return }
        started = true
        radio.addObserver(self)
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.store.prune() { self.notifySpots() }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        pruneTimer = t
        apply()
    }

    // MARK: Options

    public var nodes: [DXClusterNode] {
        get {
            guard let data = defaults.data(forKey: Key.nodes),
                  let list = try? JSONDecoder().decode([DXClusterNode].self, from: data), !list.isEmpty
            else { return DXClusterNode.defaults }
            return list
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Key.nodes)
            if nodeIndex >= newValue.count { nodeIndex = 0 } else { apply(restartCluster: true) }
        }
    }

    public var nodeIndex: Int {
        get { min(max(defaults.integer(forKey: Key.node), 0), max(nodes.count - 1, 0)) }
        set { defaults.set(newValue, forKey: Key.node); apply(restartCluster: true) }
    }

    /// The labels on the waterfall; the feeds run only while they show.
    public var showSpots: Bool {
        get { defaults.bool(forKey: Key.show) }
        set { defaults.set(newValue, forKey: Key.show); apply(); notifySpots() }
    }

    public var useCluster: Bool {
        get { defaults.object(forKey: Key.cluster) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.cluster); apply() }
    }

    public var useRBNCW: Bool {
        get { defaults.bool(forKey: Key.rbnCW) }
        set { defaults.set(newValue, forKey: Key.rbnCW); apply() }
    }

    public var useRBNDigital: Bool {
        get { defaults.bool(forKey: Key.rbnDigital) }
        set { defaults.set(newValue, forKey: Key.rbnDigital); apply() }
    }

    public static let ages = [5, 10, 15, 30, 60]

    public var maxAgeMinutes: Int {
        get { let v = defaults.integer(forKey: Key.age); return Self.ages.contains(v) ? v : 15 }
        set {
            defaults.set(newValue, forKey: Key.age)
            store.maxAge = TimeInterval(newValue * 60)
            if store.prune() { notifySpots() }
        }
    }

    public func clearSpots() {
        store.removeAll()
        notifySpots()
    }

    // MARK: Feeds

    private var callsign: String {
        (radio.station?.callsign ?? "").trimmingCharacters(in: .whitespaces)
    }

    private func node(for feed: Feed) -> DXClusterNode? {
        switch feed {
        case .cluster: return nodes.indices.contains(nodeIndex) ? nodes[nodeIndex] : nil
        case .rbnCW: return .rbnCW
        case .rbnDigital: return .rbnDigital
        }
    }

    private func wanted(_ feed: Feed) -> Bool {
        guard started, showSpots, !callsign.isEmpty else { return false }
        switch feed {
        case .cluster: return useCluster
        case .rbnCW: return useRBNCW
        case .rbnDigital: return useRBNDigital
        }
    }

    /// Starts the feeds that are on, stops the others.
    private func apply(restartCluster: Bool = false) {
        for feed in Feed.allCases {
            let node = node(for: feed)
            if let c = clients[feed], !wanted(feed) || c.node != node || (feed == .cluster && restartCluster) {
                c.stop()
                clients[feed] = nil
                states[feed] = nil
            }
            guard wanted(feed), let node, clients[feed] == nil else { continue }
            let c = DXClusterClient(node: node)
            c.onSpot = { [weak self] spot in
                MainActor.assumeIsolated { self?.received(spot) }
            }
            c.onState = { [weak self, weak c] state in
                MainActor.assumeIsolated {
                    guard let self, let c, self.clients[feed] === c else { return }
                    self.states[feed] = state
                    NotificationCenter.default.post(name: Self.stateChanged, object: self)
                }
            }
            clients[feed] = c
            states[feed] = "Connecting"
            c.start(call: callsign)
        }
        NotificationCenter.default.post(name: Self.stateChanged, object: self)
    }

    private func received(_ spot: DXSpot) {
        if store.add(spot) { notifySpots() }
    }

    /// At most a few redraws a second, however many spots come in.
    private func notifySpots() {
        guard !pendingNotify else { return }
        pendingNotify = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingNotify = false
                NotificationCenter.default.post(name: Self.spotsChanged, object: self)
            }
        }
    }

    /// For the options panel: one line per feed, or why nothing runs.
    public var statusText: String {
        guard showSpots else { return "Spots off" }
        guard !callsign.isEmpty else { return "Waiting for the station's callsign (set it on the radio)" }
        var lines: [String] = []
        for feed in Feed.allCases where clients[feed] != nil {
            let name = node(for: feed)?.name ?? ""
            lines.append("\(name): \(states[feed] ?? "")")
        }
        if lines.isEmpty { return "No source selected" }
        lines.append("\(store.spots.count) spots, last \(maxAgeMinutes) min")
        return lines.joined(separator: "\n")
    }

    // MARK: RadioObserver

    private var loggedCall = ""

    public func radioDidUpdateStation(_ radio: Radio) {
        // Another callsign: log in again with it.
        guard callsign != loggedCall else { return }
        loggedCall = callsign
        for (feed, c) in clients { c.stop(); clients[feed] = nil }
        apply()
    }
}
#endif
