#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch

/// CI-V over the network server of the 1KO125 firmware (the protocol wfview
/// uses with Icom radios).
///
/// Sequence, mirroring what the firmware expects (src/cat/lan/cat_lan.cpp):
///
///   control port 50001:  are-you-there → i-am-here (+ ready)
///                        are-you-ready → login → login reply
///                        token request → token reply + capabilities + conninfo
///                        conninfo (stream request) → status (CI-V/audio ports)
///   CI-V port 50002:     are-you-there → i-am-here, are-you-ready → open
///                        then CI-V frames both ways.
///
/// Pings go to the control port every 500 ms (the firmware drops a client
/// after 15 s without them) and the token is renewed every 60 s.
/// All state lives on a private serial queue.
public final class LANTransport: RadioTransport, @unchecked Sendable {
    public struct Configuration: Sendable, Equatable {
        public var host: String
        public var controlPort: UInt16 = 50001
        /// The firmware accepts root/root (AUTH_USERNAME / AUTH_PASSWORD).
        public var username = "root"
        public var password = "root"
        public var clientName = "X6100 Mac"
        /// Reconnect by itself when the radio stops answering.
        public var autoReconnect = true
        /// Ask the radio for receive audio on the audio port.
        public var receiveAudio = true
        /// Must divide the radio's 48 kHz capture rate.
        public var audioSampleRate: UInt32 = 16_000

        public init(host: String) { self.host = host }
    }

    private enum Stage: Int, Comparable {
        case idle, controlHello, controlReady, login, token, radioInfo, streamRequest, civHello, civReady, civOpen, connected
        static func < (a: Stage, b: Stage) -> Bool { a.rawValue < b.rawValue }

        var label: String {
            switch self {
            case .idle: return "Idle"
            case .controlHello, .controlReady: return "Contacting radio…"
            case .login, .token: return "Logging in…"
            case .radioInfo, .streamRequest: return "Opening stream…"
            case .civHello, .civReady, .civOpen: return "Opening CI-V…"
            case .connected: return "Connected"
            }
        }
    }

    public let configuration: Configuration

    private let queue = DispatchQueue(label: "X6100Kit.LANTransport")
    private var eventQueue: DispatchQueue = .main
    private var eventHandler: (@Sendable (TransportEvent) -> Void)?

    private var control: UDPSocket?
    private var civ: UDPSocket?
    private var audio: UDPSocket?
    private var audioHandler: (@Sendable ([Int16], UInt16) -> Void)?
    private enum AudioStage { case off, hello, ready }
    private var audioStage = AudioStage.off
    private var audioSendSeq: UInt16 = 0
    private var nextAudioHello: UInt64 = 0
    private var timer: DispatchSourceTimer?

    private var stage: Stage = .idle
    private var radioName = "X6100"
    private var myID: UInt32 = 0
    private var remoteID: UInt32 = 0
    private var controlSeq: UInt16 = 1
    private var civPacketSeq: UInt16 = 1
    private var civSeq: UInt16 = 0
    private var pingSeq: UInt16 = 0
    private var innerSeq: UInt16 = 0x30
    private var tokenRequest: UInt16 = 0
    private var token: UInt32 = 0
    private var guid = [UInt8](repeating: 0, count: 16)

    private var stageDeadline: UInt64 = 0
    private var nextHello: UInt64 = 0
    private var nextPing: UInt64 = 0
    private var nextTokenRenewal: UInt64 = 0
    private var lastControlReceive: UInt64 = 0
    private var retryAt: UInt64?
    private var lastError: String?

    private static let ms: UInt64 = 1_000_000
    private static let helloInterval = 500 * ms
    private static let pingInterval = 500 * ms
    private static let stageTimeout = 3_000 * ms
    private static let linkTimeout = 5_000 * ms
    private static let retryDelay = 2_000 * ms
    private static let tokenRenewal = 60_000 * ms

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    deinit {
        timer?.cancel()
        control?.close()
        civ?.close()
        audio?.close()
    }

    // MARK: RadioTransport

    public func connect(events: @escaping @Sendable (TransportEvent) -> Void, on callbackQueue: DispatchQueue) {
        queue.async {
            self.eventHandler = events
            self.eventQueue = callbackQueue
            self.startTimer()
            self.startSession()
        }
    }

    public func disconnect() {
        queue.async {
            self.sendGoodbye()
            self.teardown()
            self.timer?.cancel()
            self.timer = nil
            self.retryAt = nil
            self.report(.disconnected)
            self.eventHandler = nil
        }
    }

    public func send(civ frame: [UInt8]) {
        queue.async {
            guard self.stage >= .civOpen, let civ = self.civ else { return }
            let packet = LANPacket.civ(seq: self.nextCIVPacketSeq(), sentID: self.myID, receivedID: self.remoteID,
                                       civSeq: self.nextCIVSeq(), frame: frame)
            self.transmit(packet, on: civ)
        }
    }

    public func send(audio samples: [Int16]) {
        guard !samples.isEmpty else { return }
        queue.async {
            guard self.audioStage == .ready, let audio = self.audio else { return }
            let packet = LANPacket.audio(sentID: self.myID, receivedID: self.remoteID,
                                         sendSeq: self.audioSendSeq, samples: samples)
            self.audioSendSeq &+= 1
            self.transmit(packet, on: audio)
        }
    }

    public func setAudioHandler(_ handler: (@Sendable ([Int16], UInt16) -> Void)?) {
        queue.async { self.audioHandler = handler }
    }

    // MARK: Session

    private func startSession() {
        teardown()
        retryAt = nil
        lastError = nil

        let socket: UDPSocket
        do {
            socket = try UDPSocket(host: configuration.host, port: configuration.controlPort, queue: queue)
        } catch {
            sessionFailed("\(error)")
            return
        }
        control = socket
        socket.start(onReceive: { [weak self] in self?.handleControl($0) },
                     onError: { [weak self] in self?.socketError($0) })

        myID = UInt32(socket.localPort) | (UInt32.random(in: 1...0xFFFF) << 16)
        remoteID = 0
        controlSeq = 1
        civPacketSeq = 1
        civSeq = 0
        pingSeq = 0
        innerSeq = 0x30
        tokenRequest = UInt16.random(in: 1...0xFFFF)
        token = 0
        nextHello = 0
        enter(.controlHello)
    }

    private func enter(_ s: Stage) {
        stage = s
        stageDeadline = now() + Self.stageTimeout
        if s == .connected {
            report(.connected(radioName: radioName))
        } else {
            report(.connecting(s.label))
        }
    }

    private func sessionFailed(_ reason: String) {
        teardown()
        if configuration.autoReconnect {
            retryAt = now() + Self.retryDelay
            report(.connecting("\(reason) — retrying…"))
        } else {
            timer?.cancel()
            timer = nil
            report(.failed(reason))
        }
    }

    private func teardown() {
        control?.close()
        civ?.close()
        audio?.close()
        control = nil
        civ = nil
        audio = nil
        audioStage = .off
        stage = .idle
    }

    private func sendGoodbye() {
        if let audio, audioStage != .off {
            transmit(LANPacket.control(type: LANPacket.typeDisconnect, seq: 0, sentID: myID, receivedID: remoteID),
                     on: audio)
        }
        if let civ, stage >= .civOpen {
            transmit(LANPacket.openClose(seq: nextCIVPacketSeq(), sentID: myID, receivedID: remoteID,
                                         civSeq: nextCIVSeq(), open: false), on: civ)
        }
        if let control, stage >= .controlReady {
            transmit(LANPacket.control(type: LANPacket.typeDisconnect, seq: 0, sentID: myID, receivedID: remoteID),
                     on: control)
        }
    }

    // MARK: Timer

    private func startTimer() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    private func tick() {
        let t = now()

        if let retryAt {
            if t >= retryAt { startSession() }
            return
        }
        guard stage != .idle else { return }

        switch stage {
        case .controlHello where t >= nextHello:
            if let control {
                transmit(LANPacket.control(type: LANPacket.typeAreYouThere, seq: 0, sentID: myID, receivedID: 0),
                         on: control)
            }
            nextHello = t + Self.helloInterval
        case .civHello where t >= nextHello:
            if let civ {
                transmit(LANPacket.control(type: LANPacket.typeAreYouThere, seq: 0, sentID: myID, receivedID: 0), on: civ)
            }
            nextHello = t + Self.helloInterval
        default:
            break
        }

        if audioStage == .hello, t >= nextAudioHello, let audio {
            transmit(LANPacket.control(type: LANPacket.typeAreYouThere, seq: 0, sentID: myID, receivedID: 0), on: audio)
            nextAudioHello = t + Self.helloInterval
        }

        if stage >= .controlReady, t >= nextPing {
            pingSeq &+= 1
            let time = UInt32(truncatingIfNeeded: t / Self.ms)
            if let control {
                transmit(LANPacket.ping(seq: pingSeq, sentID: myID, receivedID: remoteID, time: time), on: control)
            }
            if stage >= .civOpen, let civ {
                transmit(LANPacket.ping(seq: pingSeq, sentID: myID, receivedID: remoteID, time: time), on: civ)
            }
            if audioStage == .ready, let audio {
                transmit(LANPacket.ping(seq: pingSeq, sentID: myID, receivedID: remoteID, time: time), on: audio)
            }
            nextPing = t + Self.pingInterval
        }

        if stage > .token, t >= nextTokenRenewal, let control {
            transmit(LANPacket.token(seq: nextControlSeq(), sentID: myID, receivedID: remoteID,
                                     auth: nextAuth(), requestType: LANPacket.tokenRenew), on: control)
            nextTokenRenewal = t + Self.tokenRenewal
        }

        if stage == .connected {
            if t - lastControlReceive > Self.linkTimeout {
                sessionFailed("Radio not responding")
            }
        } else if t > stageDeadline {
            if lastError == nil, stage == .controlHello {
                // The firmware (1KO125 v1.3, as wfview's server) does not
                // answer at all while another client is logged in.
                sessionFailed("No answer from \(configuration.host): the radio may be in use by another client "
                              + "(wfview or another computer), or it is not reachable")
            } else {
                sessionFailed(lastError ?? "No answer from \(configuration.host) (\(stage.label.lowercased().dropLast()))")
            }
        }
    }

    // MARK: Control port

    private func handleControl(_ b: [UInt8]) {
        guard let control, let h = LANPacket.header(b) else { return }
        lastControlReceive = now()
        lastError = nil

        if b.count == LANPacket.controlSize {
            switch h.type {
            case LANPacket.typeIAmHere where stage == .controlHello:
                remoteID = h.sentID
                transmit(LANPacket.control(type: LANPacket.typeAreYouReady, seq: 1, sentID: myID, receivedID: remoteID),
                         on: control)
                nextPing = 0
                enter(.controlReady)
            case LANPacket.typeAreYouReady where stage == .controlReady:
                transmit(LANPacket.login(seq: nextControlSeq(), sentID: myID, receivedID: remoteID, auth: nextAuth(),
                                         username: configuration.username, password: configuration.password,
                                         clientName: configuration.clientName), on: control)
                enter(.login)
            case LANPacket.typeDisconnect:
                sessionFailed("The radio closed the connection")
            default:
                break   // retransmit requests: the firmware never sends them
            }
            return
        }

        if b.count == LANPacket.pingSize, h.type == LANPacket.typePing {
            if b[0x10] == 0x00 {
                transmit(LANPacket.pingReply(to: b, sentID: myID, receivedID: remoteID), on: control)
            }
            return
        }

        guard h.type == LANPacket.typeData else { return }
        let r = ByteReader(b)

        switch b.count {
        case LANPacket.loginResponseSize where stage == .login:
            if r.u32le(0x30) != 0 {
                lastError = "Login refused by the radio"
                sessionFailed("Login refused by the radio")
                return
            }
            token = r.u32le(0x1C)
            transmit(LANPacket.token(seq: nextControlSeq(), sentID: myID, receivedID: remoteID,
                                     auth: nextAuth(), requestType: LANPacket.tokenNew), on: control)
            enter(.token)

        case LANPacket.tokenSize:
            token = r.u32le(0x1C)
            if stage == .token {
                nextTokenRenewal = now() + Self.tokenRenewal
                enter(.radioInfo)
            }

        case LANPacket.capabilitiesSize:
            let name = r.string(0x42 + 0x10, 32)
            if !name.isEmpty { radioName = name }

        case LANPacket.connInfoSize where stage == .radioInfo:
            guid = r.slice(0x20, 16)
            transmit(LANPacket.connInfo(seq: nextControlSeq(), sentID: myID, receivedID: remoteID, auth: nextAuth(),
                                        guid: guid, radioName: radioName, username: configuration.username,
                                        rxAudio: configuration.receiveAudio, sampleRate: configuration.audioSampleRate,
                                        civPort: 0, audioPort: 0), on: control)
            enter(.streamRequest)

        case LANPacket.statusSize where stage == .streamRequest:
            let civPort = r.u16be(0x42)
            guard r.u32le(0x30) == 0, civPort != 0 else {
                sessionFailed("The radio refused the stream")
                return
            }
            openCIV(port: civPort)
            let audioPort = r.u16be(0x46)
            if configuration.receiveAudio, audioPort != 0 {
                openAudio(port: audioPort)
            }

        default:
            break
        }
    }

    // MARK: CI-V port

    private func openCIV(port: UInt16) {
        do {
            let socket = try UDPSocket(host: configuration.host, port: port, queue: queue)
            civ = socket
            socket.start(onReceive: { [weak self] in self?.handleCIV($0) },
                         onError: { [weak self] in self?.socketError($0) })
            nextHello = 0
            enter(.civHello)
        } catch {
            sessionFailed("\(error)")
        }
    }

    private func handleCIV(_ b: [UInt8]) {
        guard let civ, let h = LANPacket.header(b) else { return }

        if b.count == LANPacket.controlSize {
            switch h.type {
            case LANPacket.typeIAmHere where stage == .civHello:
                transmit(LANPacket.control(type: LANPacket.typeAreYouReady, seq: 1, sentID: myID, receivedID: remoteID),
                         on: civ)
                enter(.civReady)
            case LANPacket.typeAreYouReady where stage == .civReady:
                transmit(LANPacket.openClose(seq: nextCIVPacketSeq(), sentID: myID, receivedID: remoteID,
                                             civSeq: nextCIVSeq(), open: true), on: civ)
                enter(.civOpen)
            default:
                break
            }
            return
        }

        if b.count == LANPacket.pingSize, h.type == LANPacket.typePing {
            if b[0x10] == 0x00 {
                transmit(LANPacket.pingReply(to: b, sentID: myID, receivedID: remoteID), on: civ)
            }
            return
        }

        if let frame = LANPacket.civPayload(b) {
            if stage == .civOpen { enter(.connected) }
            if stage == .connected { deliver(.civ(frame)) }
            return
        }

        // Reply to our open request.
        if b.count == LANPacket.openCloseSize, b[0x15] == LANPacket.magicOpen, stage == .civOpen {
            enter(.connected)
        }
    }

    // MARK: Audio port

    /// Audio is opened next to CI-V and never blocks the connection: if
    /// the radio does not answer here, control and scope keep working.
    private func openAudio(port: UInt16) {
        guard let socket = try? UDPSocket(host: configuration.host, port: port, queue: queue) else { return }
        audio = socket
        socket.start(onReceive: { [weak self] in self?.handleAudio($0) },
                     onError: { _ in })
        audioStage = .hello
        nextAudioHello = 0
    }

    private func handleAudio(_ b: [UInt8]) {
        guard let audio else { return }

        if b.count == LANPacket.controlSize, let h = LANPacket.header(b) {
            if h.type == LANPacket.typeIAmHere, audioStage == .hello {
                transmit(LANPacket.control(type: LANPacket.typeAreYouReady, seq: 1, sentID: myID, receivedID: remoteID),
                         on: audio)
                audioStage = .ready
            }
            return
        }

        if b.count == LANPacket.pingSize, LANPacket.header(b)?.type == LANPacket.typePing {
            if b[0x10] == 0x00 {
                transmit(LANPacket.pingReply(to: b, sentID: myID, receivedID: remoteID), on: audio)
            }
            return
        }

        // The firmware may start streaming before our "ready" arrives.
        if let packet = LANPacket.audioPayload(b) {
            if audioStage == .hello { audioStage = .ready }
            audioHandler?(packet.samples, packet.sequence)
        }
    }

    // MARK: Helpers

    private func transmit(_ packet: [UInt8], on socket: UDPSocket) {
        if let e = socket.send(packet) { socketError(e) }
    }

    private func socketError(_ e: Int32) {
        switch e {
        case ECONNREFUSED:
            lastError = "The radio does not answer on the network port (is the LAN server running?)"
        case EHOSTUNREACH, ENETUNREACH, EPERM:
            // On macOS 15 a denied Local Network permission shows up here.
            lastError = "\(configuration.host) unreachable (check the network and the Local Network permission)"
        default:
            lastError = UDPSocket.errorString(e)
        }
    }

    private func nextAuth() -> LANPacket.Auth {
        defer { innerSeq &+= 1 }
        return LANPacket.Auth(innerSeq: innerSeq, tokenRequest: tokenRequest, token: token)
    }

    private func nextControlSeq() -> UInt16 {
        defer { controlSeq = controlSeq == .max ? 1 : controlSeq + 1 }
        return controlSeq
    }

    private func nextCIVPacketSeq() -> UInt16 {
        defer { civPacketSeq = civPacketSeq == .max ? 1 : civPacketSeq + 1 }
        return civPacketSeq
    }

    private func nextCIVSeq() -> UInt16 {
        defer { civSeq &+= 1 }
        return civSeq
    }

    private var lastReported: TransportState?

    private func report(_ state: TransportState) {
        guard state != lastReported else { return }
        lastReported = state
        deliver(.state(state))
    }

    private func deliver(_ event: TransportEvent) {
        guard let handler = eventHandler else { return }
        eventQueue.async { handler(event) }
    }

    private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
}
