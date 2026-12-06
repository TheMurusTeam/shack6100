/// Where the transmit audio comes from.
public enum TransmitSource: Sendable {
    /// The Mac's default microphone (phone), until stopped.
    case microphone
    /// Generated audio (RTTY, FT8, SSTV…), 16-bit mono at
    /// `Radio.transmitSampleRate`; the transmission ends by itself when it
    /// has been played.
    case audio([Int16])

    public enum Kind: Sendable {
        case microphone
        case audio
    }

    public var kind: Kind {
        switch self {
        case .microphone: return .microphone
        case .audio: return .audio
        }
    }
}
