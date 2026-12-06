import Foundation

/// A DX Cluster spot: someone heard `call` on `frequency`.
/// From a cluster node ("DX de IK2ABC: 14025.0 JA1XYZ CW 579 1432Z") or
/// from the Reverse Beacon Network (skimmers, "DX de DK8NE-#: …").
public struct DXSpot: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case cluster, rbn
    }

    /// Hz.
    public let frequency: Int
    public let call: String
    public let spotter: String
    public let comment: String
    /// "CW", "RTTY", "FT8", "FT4", "SSB", … when the comment says so.
    public let mode: String?
    public let source: Source
    /// When it arrived (the line's UTC time is only HHMM).
    public let time: Date

    public init(frequency: Int, call: String, spotter: String, comment: String, mode: String?,
                source: Source, time: Date) {
        self.frequency = frequency
        self.call = call
        self.spotter = spotter
        self.comment = comment
        self.mode = mode
        self.source = source
        self.time = time
    }

    private static let modes = ["CW", "RTTY", "FT8", "FT4", "FT2", "PSK31", "PSK", "SSB", "USB", "LSB", "AM", "FM",
                                "JT65", "JT9", "MSK144", "Q65", "SSTV", "OLIVIA", "JS8"]

    /// One line of a cluster or RBN feed, or nil when it is not a spot:
    /// "DX de SPOTTER: kHz CALL comment HHMMZ [locator]".
    public static func parse(_ line: String, now: Date = Date()) -> DXSpot? {
        // Bells and other control characters some nodes add, out.
        let s = String(String.UnicodeScalarView(line.unicodeScalars.filter { $0.value >= 32 }))
            .trimmingCharacters(in: .whitespaces)
        guard s.uppercased().hasPrefix("DX DE ") else { return nil }
        var rest = s.dropFirst(6)
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let spotter = rest[..<colon].trimmingCharacters(in: .whitespaces)
        rest = rest[rest.index(after: colon)...]
        let parts = rest.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2, let khz = Double(parts[0]), khz > 100 else { return nil }
        let call = String(parts[1]).uppercased()
        guard call.count >= 3, call.contains(where: \.isNumber) else { return nil }
        var comment = parts.count > 2 ? String(parts[2]) : ""
        // The time (and, on some nodes, a locator) at the end.
        if let r = comment.range(of: #"\s*\d{4}Z(\s+[A-R]{2}\d{2})?\s*$"#, options: .regularExpression) {
            comment = String(comment[..<r.lowerBound])
        }
        comment = comment.trimmingCharacters(in: .whitespaces)
        let words = comment.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let mode = words.first { modes.contains(String($0)) }.map(String.init)
        let rbn = spotter.hasSuffix("-#")
        return DXSpot(frequency: Int((khz * 1000).rounded()), call: call, spotter: spotter, comment: comment,
                      mode: mode, source: rbn ? .rbn : .cluster, time: now)
    }
}

/// The spots of the last minutes: one per station and kHz (the RBN sends
/// the same station from many skimmers), the newest kept.
public struct DXSpotStore: Sendable {
    public private(set) var spots: [DXSpot] = []
    /// Spots older than this go.
    public var maxAge: TimeInterval
    public var maxCount = 2000

    public init(maxAge: TimeInterval = 15 * 60) {
        self.maxAge = maxAge
    }

    /// True when it is new or moved (worth redrawing).
    @discardableResult
    public mutating func add(_ spot: DXSpot) -> Bool {
        let key = spot.frequency / 1000
        if let i = spots.firstIndex(where: { $0.call == spot.call && abs($0.frequency / 1000 - key) <= 1 }) {
            let changed = spots[i].frequency != spot.frequency
            // A cluster spot (a person, with a comment) is not replaced by
            // a skimmer's.
            if spots[i].source == .cluster, spot.source == .rbn, !changed {
                spots[i] = DXSpot(frequency: spots[i].frequency, call: spots[i].call, spotter: spots[i].spotter,
                                  comment: spots[i].comment, mode: spots[i].mode ?? spot.mode,
                                  source: .cluster, time: spot.time)
                return false
            }
            spots[i] = spot
            return changed
        }
        spots.append(spot)
        if spots.count > maxCount { spots.removeFirst(spots.count - maxCount) }
        return true
    }

    /// Drops the old ones; true when some went.
    @discardableResult
    public mutating func prune(now: Date = Date()) -> Bool {
        let n = spots.count
        spots.removeAll { now.timeIntervalSince($0.time) > maxAge }
        return spots.count != n
    }

    public mutating func removeAll() { spots.removeAll() }

    public func spots(in range: ClosedRange<Int>) -> [DXSpot] {
        spots.filter { range.contains($0.frequency) }
    }
}

/// Where spots come from: a cluster node, or the RBN (CW/RTTY or FT8).
public struct DXClusterNode: Sendable, Equatable, Codable {
    public var name: String
    public var host: String
    public var port: UInt16

    public init(name: String, host: String, port: UInt16) {
        self.name = name
        self.host = host
        self.port = port
    }

    /// "host:port".
    public var address: String { "\(host):\(port)" }

    /// "host:port" or "host" (port 23), as typed.
    public static func parse(_ text: String, name: String? = nil) -> DXClusterNode? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.contains(" ") else { return nil }
        let parts = t.split(separator: ":")
        guard parts.count <= 2, let host = parts.first.map(String.init), !host.isEmpty else { return nil }
        let port = parts.count == 2 ? UInt16(parts[1]) : 23
        guard let port, port > 0 else { return nil }
        return DXClusterNode(name: name ?? host, host: host, port: port)
    }

    /// A few public nodes (the list can be edited).
    public static let defaults: [DXClusterNode] = [
        DXClusterNode(name: "VE7CC", host: "dxc.ve7cc.net", port: 23),
        DXClusterNode(name: "GB7DJK", host: "gb7djk.dxcluster.net", port: 7300),
        DXClusterNode(name: "N2KI", host: "dxc.n2ki.com", port: 7300),
        DXClusterNode(name: "PI4CC", host: "dxcluster.pi4cc.nl", port: 8000),
        DXClusterNode(name: "ON0DXK", host: "on0dxk.dyndns.org", port: 8000),
    ]

    public static let rbnCW = DXClusterNode(name: "RBN CW/RTTY", host: "telnet.reversebeacon.net", port: 7000)
    public static let rbnDigital = DXClusterNode(name: "RBN FT8", host: "telnet.reversebeacon.net", port: 7001)
}

/// The text side of a telnet session: lines out of the bytes received
/// (telnet commands dropped), and whether the server is asking for the
/// callsign.
public struct TelnetLineReader: Sendable {
    private var pending: [UInt8] = []
    private var iac = 0     // bytes of a telnet command still to skip

    public init() {}

    public mutating func feed(_ data: Data) -> [String] {
        var lines: [String] = []
        for b in data {
            if iac > 0 {
                // IAC DO/DONT/WILL/WONT x: one more byte after the verb.
                if iac == 2, (251...254).contains(b) { iac = 1; continue }
                iac = 0
                continue
            }
            if b == 255 { iac = 2; continue }
            if b == 10 || b == 13 {
                if !pending.isEmpty {
                    lines.append(String(decoding: pending, as: UTF8.self))
                    pending.removeAll(keepingCapacity: true)
                }
                continue
            }
            if b == 7 || b == 0 { continue }
            pending.append(b)
            if pending.count > 4096 { pending.removeAll() }
        }
        return lines
    }

    /// What has come after the last newline (a prompt such as "login: ").
    public var partial: String { String(decoding: pending, as: UTF8.self) }

    /// A prompt for the callsign ("login:", "Please enter your call:").
    public static func isLoginPrompt(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("login") || t.contains("call:") || t.contains("callsign") || t.contains("your call")
    }
}

#if canImport(Network)
import Network

/// One telnet feed of spots (a cluster node or the RBN): logs in with the
/// callsign when asked (or after 3 s), gives out the spots, reconnects by
/// itself, waiting longer each time (10 s up to 5 min).
public final class DXClusterClient: @unchecked Sendable {
    /// Called on the main queue.
    public var onSpot: (@Sendable (DXSpot) -> Void)?
    public var onState: (@Sendable (String) -> Void)?

    public let node: DXClusterNode
    private let queue = DispatchQueue(label: "DXClusterClient")
    private var connection: NWConnection?
    private var reader = TelnetLineReader()
    private var call = ""
    private var running = false
    private var loggedIn = false
    private var retryDelay = 10.0
    private var keepAlive: DispatchSourceTimer?

    public init(node: DXClusterNode) {
        self.node = node
    }

    public func start(call: String) {
        queue.async {
            let c = call.trimmingCharacters(in: .whitespaces).uppercased()
            guard c != self.call || !self.running else { return }
            self.stopNow()
            self.call = c
            guard !c.isEmpty else { return }
            self.running = true
            self.retryDelay = 10
            self.open()
        }
    }

    public func stop() {
        queue.async {
            self.stopNow()
            self.report("Off")
        }
    }

    private func stopNow() {
        running = false
        keepAlive?.cancel()
        keepAlive = nil
        if let c = connection {
            c.send(content: Data("bye\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
        }
        connection = nil
    }

    private func open() {
        guard running, let port = NWEndpoint.Port(rawValue: node.port) else { return }
        reader = TelnetLineReader()
        loggedIn = false
        let c = NWConnection(host: NWEndpoint.Host(node.host), port: port, using: .tcp)
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, c === self.connection else { return }
            switch state {
            case .ready:
                self.report("Connected")
                self.receive(on: c)
                // Some nodes do not ask: log in anyway after 3 s.
                self.queue.asyncAfter(deadline: .now() + 3) { [weak self, weak c] in
                    guard let self, let c, c === self.connection else { return }
                    self.login(on: c)
                }
            case .failed(let e):
                self.report("Failed: \(e.localizedDescription)")
                self.lost()
            case .cancelled:
                self.lost()
            case .waiting(let e):
                self.report("Waiting: \(e.localizedDescription)")
            default:
                break
            }
        }
        c.start(queue: queue)
        report("Connecting")
    }

    private func login(on c: NWConnection) {
        guard !loggedIn else { return }
        loggedIn = true
        c.send(content: Data("\(call)\r\n".utf8), completion: .idempotent)
        retryDelay = 10
        // A newline every 5 minutes keeps idle links open.
        keepAlive?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 300, repeating: 300)
        t.setEventHandler { [weak c] in c?.send(content: Data("\r\n".utf8), completion: .idempotent) }
        t.resume()
        keepAlive = t
        report("Logged in as \(call)")
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak c] data, _, done, error in
            guard let self, let c, c === self.connection else { return }
            if let data, !data.isEmpty {
                for line in self.reader.feed(data) {
                    if let spot = DXSpot.parse(line) {
                        let cb = self.onSpot
                        DispatchQueue.main.async { cb?(spot) }
                    } else if !self.loggedIn, TelnetLineReader.isLoginPrompt(line) {
                        self.login(on: c)
                    }
                }
                if !self.loggedIn, TelnetLineReader.isLoginPrompt(self.reader.partial) { self.login(on: c) }
            }
            if done || error != nil {
                c.cancel()
                self.lost()
            } else {
                self.receive(on: c)
            }
        }
    }

    private func lost() {
        keepAlive?.cancel()
        keepAlive = nil
        connection = nil
        guard running else { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 300)
        report("Offline, retrying in \(Int(delay)) s")
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.running, self.connection == nil else { return }
            self.open()
        }
    }

    private func report(_ s: String) {
        let cb = onState
        DispatchQueue.main.async { cb?(s) }
    }
}
#endif
