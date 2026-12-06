import Foundation

/// A reception report from PSK Reporter (pskreporter.info, by Philip
/// Gladstone N1DQ), as its MQTT feed gives it (mqtt.pskreporter.info, by
/// Tom Fanning M0LTE).
public struct PSKSpot: Decodable, Equatable, Sendable {
    /// Unique number of the spot (duplicates have the same).
    public let sequence: Int
    public let frequency: Int
    /// "20m".
    public let band: String
    /// "FT8".
    public let mode: String
    /// SNR at the receiver, dB.
    public let report: Int
    /// When it was received (seconds since 1970).
    public let time: Double
    public let senderCall: String
    public let senderLocator: String
    public let receiverCall: String
    public let receiverLocator: String

    enum CodingKeys: String, CodingKey {
        case sequence = "sq", frequency = "f", band = "b", mode = "md", report = "rp", time = "t"
        case senderCall = "sc", senderLocator = "sl", receiverCall = "rc", receiverLocator = "rl"
    }

    public init(sequence: Int, frequency: Int, band: String, mode: String, report: Int, time: Double,
                senderCall: String, senderLocator: String, receiverCall: String, receiverLocator: String) {
        self.sequence = sequence
        self.frequency = frequency
        self.band = band
        self.mode = mode
        self.report = report
        self.time = time
        self.senderCall = senderCall
        self.senderLocator = senderLocator
        self.receiverCall = receiverCall
        self.receiverLocator = receiverLocator
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sequence = try c.decode(Int.self, forKey: .sequence)
        frequency = try c.decodeIfPresent(Int.self, forKey: .frequency) ?? 0
        band = try c.decodeIfPresent(String.self, forKey: .band) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? ""
        report = try c.decodeIfPresent(Int.self, forKey: .report) ?? 0
        time = try c.decodeIfPresent(Double.self, forKey: .time) ?? 0
        senderCall = try c.decodeIfPresent(String.self, forKey: .senderCall) ?? ""
        senderLocator = try c.decodeIfPresent(String.self, forKey: .senderLocator) ?? ""
        receiverCall = try c.decodeIfPresent(String.self, forKey: .receiverCall) ?? ""
        receiverLocator = try c.decodeIfPresent(String.self, forKey: .receiverLocator) ?? ""
    }

    public static func parse(_ payload: Data) -> PSKSpot? {
        try? JSONDecoder().decode(PSKSpot.self, from: payload)
    }
}

public enum PSKReporter {
    public static let host = "mqtt.pskreporter.info"
    /// MQTT over TLS.
    public static let port: UInt16 = 1884
    public static let credit = "Spots: PSK Reporter (N1DQ) · MQTT feed: M0LTE"

    /// The topic for the spots of what `call` sends, on any band and mode.
    /// In topics "/" becomes ".".
    public static func senderTopic(_ call: String) -> String {
        "pskr/filter/v2/+/+/\(topicCall(call))/#"
    }

    static func topicCall(_ call: String) -> String {
        call.uppercased().replacingOccurrences(of: "/", with: ".")
            .filter { $0 != "+" && $0 != "#" && $0 != " " }
    }

    /// A client ID: the program's name and the callsign, plus a random part
    /// (an ID used twice disconnects the first connection).
    public static func clientID(call: String) -> String {
        let c = topicCall(call).replacingOccurrences(of: ".", with: "-")
        return "x6100-mac-\(c.isEmpty ? "nocall" : c)-\(String(UInt32.random(in: 0...0xFFFF), radix: 16))"
    }
}

/// The little of MQTT 3.1.1 a subscriber needs (QoS 0).
public enum MQTT {
    public enum Packet: Equatable, Sendable {
        case connAck(returnCode: UInt8)
        case subAck(packetID: UInt16)
        case publish(topic: String, payload: Data)
        case pingResp
        case other(type: UInt8)
    }

    public static func connect(clientID: String, keepAlive: UInt16) -> Data {
        var body = Data()
        body.append(string: "MQTT")
        body.append(4)              // protocol level 3.1.1
        body.append(0x02)           // clean session, no credentials
        body.append(uint16: keepAlive)
        body.append(string: clientID)
        return packet(0x10, body)
    }

    public static func subscribe(packetID: UInt16, topics: [String]) -> Data {
        var body = Data()
        body.append(uint16: packetID)
        for t in topics {
            body.append(string: t)
            body.append(0)          // QoS 0
        }
        return packet(0x82, body)
    }

    public static let pingReq = Data([0xC0, 0])
    public static let disconnect = Data([0xE0, 0])

    static func packet(_ header: UInt8, _ body: Data) -> Data {
        var d = Data([header])
        var n = body.count
        repeat {
            var b = UInt8(n % 128)
            n /= 128
            if n > 0 { b |= 0x80 }
            d.append(b)
        } while n > 0
        d.append(body)
        return d
    }

    /// Splits the bytes received into packets; what is left waits for more.
    public struct Reader: Sendable {
        private var buffer = Data()

        public init() {}

        public mutating func feed(_ data: Data) -> [Packet] {
            buffer.append(data)
            var out: [Packet] = []
            while let (packet, used) = Self.next(buffer) {
                out.append(packet)
                buffer.removeFirst(used)
            }
            if buffer.isEmpty { buffer = Data() }    // indices back to 0
            return out
        }

        static func next(_ d: Data) -> (Packet, Int)? {
            let b = [UInt8](d.prefix(5))
            guard b.count >= 2 else { return nil }
            var length = 0, multiplier = 1, i = 1
            while true {
                guard i < b.count, i <= 4 else { return nil }
                length += Int(b[i] & 0x7F) * multiplier
                multiplier *= 128
                i += 1
                if b[i - 1] & 0x80 == 0 { break }
            }
            guard d.count >= i + length else { return nil }
            let start = d.startIndex + i
            let body = Data(d[start..<(start + length)])
            return (parse(b[0], body), i + length)
        }

        static func parse(_ header: UInt8, _ body: Data) -> Packet {
            let bytes = [UInt8](body)
            switch header >> 4 {
            case 2:
                return .connAck(returnCode: bytes.count >= 2 ? bytes[1] : 0xFF)
            case 9:
                return .subAck(packetID: bytes.count >= 2 ? UInt16(bytes[0]) << 8 | UInt16(bytes[1]) : 0)
            case 13:
                return .pingResp
            case 3:
                guard bytes.count >= 2 else { return .other(type: 3) }
                let n = Int(bytes[0]) << 8 | Int(bytes[1])
                guard bytes.count >= 2 + n else { return .other(type: 3) }
                let topic = String(decoding: bytes[2..<(2 + n)], as: UTF8.self)
                var start = 2 + n
                if (header >> 1) & 3 > 0 { start += 2 }   // packet ID (QoS 1, 2)
                return .publish(topic: topic, payload: Data(bytes[min(start, bytes.count)...]))
            default:
                return .other(type: header >> 4)
            }
        }
    }
}

extension Data {
    mutating func append(uint16 v: UInt16) {
        append(UInt8(v >> 8))
        append(UInt8(v & 0xFF))
    }

    mutating func append(string s: String) {
        let u = Array(s.utf8)
        append(uint16: UInt16(u.count))
        append(contentsOf: u)
    }
}

#if canImport(Network)
import Network

/// Spots of what one callsign sends, live from PSK Reporter's MQTT feed.
/// Reconnects by itself, waiting longer each time (5 s up to 2 min).
public final class PSKReporterClient: @unchecked Sendable {
    /// Called on the main queue.
    public var onSpot: (@Sendable (PSKSpot) -> Void)?
    public var onState: (@Sendable (String) -> Void)?

    private let queue = DispatchQueue(label: "PSKReporterClient")
    private var connection: NWConnection?
    private var reader = MQTT.Reader()
    private var call = ""
    private var running = false
    private var retryDelay = 5.0
    private var pingTimer: DispatchSourceTimer?
    private var seen: [Int] = []
    private static let keepAlive: UInt16 = 60

    public init() {}

    /// Follows the spots of `call` (nothing for an empty call).
    public func start(call: String) {
        queue.async {
            let c = call.trimmingCharacters(in: .whitespaces)
            guard c != self.call || !self.running else { return }
            self.stopNow()
            self.call = c
            guard !c.isEmpty else { return }
            self.running = true
            self.retryDelay = 5
            self.open()
        }
    }

    public func stop() {
        queue.async { self.stopNow() }
    }

    private func stopNow() {
        running = false
        pingTimer?.cancel()
        pingTimer = nil
        if let c = connection {
            c.send(content: MQTT.disconnect, completion: .contentProcessed { _ in c.cancel() })
        }
        connection = nil
    }

    private func open() {
        guard running else { return }
        reader = MQTT.Reader()
        let c = NWConnection(host: NWEndpoint.Host(PSKReporter.host),
                             port: NWEndpoint.Port(rawValue: PSKReporter.port)!, using: .tls)
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, c === self.connection else { return }
            switch state {
            case .ready:
                c.send(content: MQTT.connect(clientID: PSKReporter.clientID(call: self.call),
                                             keepAlive: Self.keepAlive), completion: .idempotent)
                self.receive(on: c)
            case .failed, .cancelled:
                self.lost()
            case .waiting:
                self.report("PSK Reporter: waiting for the network")
            default:
                break
            }
        }
        c.start(queue: queue)
        report("PSK Reporter: connecting")
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak c] data, _, done, error in
            guard let self, let c, c === self.connection else { return }
            if let data, !data.isEmpty {
                for p in self.reader.feed(data) { self.handle(p, on: c) }
            }
            if done || error != nil {
                c.cancel()
                self.lost()
            } else {
                self.receive(on: c)
            }
        }
    }

    private func handle(_ p: MQTT.Packet, on c: NWConnection) {
        switch p {
        case .connAck(let code):
            guard code == 0 else {
                report("PSK Reporter: refused (\(code))")
                c.cancel()
                return
            }
            retryDelay = 5
            c.send(content: MQTT.subscribe(packetID: 1, topics: [PSKReporter.senderTopic(call)]),
                   completion: .idempotent)
            startPings(on: c)
        case .subAck:
            report("PSK Reporter: listening for \(call.uppercased())")
        case .publish(_, let payload):
            guard let spot = PSKSpot.parse(payload), !seen.contains(spot.sequence) else { return }
            seen.append(spot.sequence)
            if seen.count > 500 { seen.removeFirst(seen.count - 500) }
            let cb = onSpot
            DispatchQueue.main.async { cb?(spot) }
        default:
            break
        }
    }

    private func startPings(on c: NWConnection) {
        pingTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        let every = Double(Self.keepAlive) * 0.75
        t.schedule(deadline: .now() + every, repeating: every)
        t.setEventHandler { [weak c] in c?.send(content: MQTT.pingReq, completion: .idempotent) }
        t.resume()
        pingTimer = t
    }

    private func lost() {
        pingTimer?.cancel()
        pingTimer = nil
        connection = nil
        guard running else { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 120)
        report("PSK Reporter: offline, retrying in \(Int(delay)) s")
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
