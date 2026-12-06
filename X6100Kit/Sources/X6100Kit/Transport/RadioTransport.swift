import Dispatch

/// Connection state reported by a transport.
public enum TransportState: Equatable, Sendable {
    case disconnected
    /// Working on it; the string says which step, for the status line.
    case connecting(String)
    case connected(radioName: String)
    case failed(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

public enum TransportEvent: Sendable {
    case state(TransportState)
    /// Raw CI-V bytes from the radio (one or more frames, or part of one).
    case civ([UInt8])
}

/// A link to the radio that carries CI-V (and later audio).
///
/// LAN (the Icom-compatible network server of the firmware) is the first
/// implementation; USB serial will be the second. The UI and the radio model
/// only ever talk to this protocol.
public protocol RadioTransport: AnyObject, Sendable {
    /// Starts connecting. Events are delivered on `queue`, in order.
    /// Calling it again restarts the connection.
    func connect(events: @escaping @Sendable (TransportEvent) -> Void, on queue: DispatchQueue)
    /// Closes the link politely. A `.disconnected` event follows.
    func disconnect()
    /// Sends one complete CI-V frame. Dropped if not connected.
    func send(civ frame: [UInt8])
    /// Receive audio: 16-bit mono PCM and the packet sequence number.
    /// Called on the transport's own queue (not the main thread) so audio
    /// never waits behind the UI. Set it before `connect`.
    func setAudioHandler(_ handler: (@Sendable (_ samples: [Int16], _ sequence: UInt16) -> Void)?)
    /// Transmit audio to the radio: 16-bit mono PCM at the receive sample
    /// rate. Dropped while the audio stream is not up. Any thread.
    func send(audio samples: [Int16])
}
