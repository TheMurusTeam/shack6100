// CI-V framing: FE FE <to> <from> <command> <payload...> FD

public struct CIVFrame: Equatable, Sendable, CustomStringConvertible {
    public static let preamble: UInt8 = 0xFE
    public static let end: UInt8 = 0xFD

    /// The X6100 running 1KO125 presents itself as an IC-705 (LOCAL_ADDRESS).
    public static let radioAddress: UInt8 = 0xA4
    /// Conventional address of a controlling computer.
    public static let controllerAddress: UInt8 = 0xE0
    /// Transceive notifications and scope data are sent to address 00.
    public static let broadcastAddress: UInt8 = 0x00

    public static let ok: UInt8 = 0xFB
    public static let ng: UInt8 = 0xFA

    public var to: UInt8
    public var from: UInt8
    public var command: UInt8
    /// Everything between the command byte and FD (sub-command included).
    public var payload: [UInt8]

    public init(to: UInt8 = CIVFrame.radioAddress,
                from: UInt8 = CIVFrame.controllerAddress,
                command: UInt8,
                payload: [UInt8] = []) {
        self.to = to
        self.from = from
        self.command = command
        self.payload = payload
    }

    public var bytes: [UInt8] {
        [Self.preamble, Self.preamble, to, from, command] + payload + [Self.end]
    }

    /// Parses exactly one complete frame.
    public init?(bytes: [UInt8]) {
        var parser = CIVStreamParser()
        let frames = parser.feed(bytes)
        guard frames.count == 1 else { return nil }
        self = frames[0]
    }

    public var description: String {
        bytes.map { String(format2: $0) }.joined(separator: " ")
    }
}

/// Splits a byte stream into CI-V frames. Over the LAN every UDP datagram
/// carries one frame, but the future USB serial transport delivers an
/// arbitrary byte stream, so both go through this parser.
public struct CIVStreamParser: Sendable {
    private var buffer: [UInt8] = []
    /// Longest frame we accept (a scope frame is about 500 bytes).
    public var maxFrameLength = 2048

    public init() {}

    public mutating func feed<S: Sequence>(_ bytes: S) -> [CIVFrame] where S.Element == UInt8 {
        buffer.append(contentsOf: bytes)
        var frames: [CIVFrame] = []

        while true {
            // Find FE FE.
            guard let start = findPreamble() else {
                // Keep a trailing FE in case the second one arrives next.
                if buffer.last == CIVFrame.preamble { buffer = [CIVFrame.preamble] } else { buffer.removeAll() }
                break
            }
            if start > 0 { buffer.removeFirst(start) }
            // Skip any extra FE bytes.
            var i = 2
            while i < buffer.count, buffer[i] == CIVFrame.preamble { i += 1 }
            if i > 2 { buffer.removeFirst(i - 2) }

            guard let endIndex = buffer.firstIndex(of: CIVFrame.end) else {
                if buffer.count > maxFrameLength { buffer.removeAll() }
                break
            }
            let frameBytes = Array(buffer[0...endIndex])
            buffer.removeFirst(endIndex + 1)

            // FE FE to from cmd FD is the shortest valid frame.
            guard frameBytes.count >= 6 else { continue }
            frames.append(CIVFrame(to: frameBytes[2],
                                   from: frameBytes[3],
                                   command: frameBytes[4],
                                   payload: Array(frameBytes[5..<(frameBytes.count - 1)])))
        }
        return frames
    }

    private func findPreamble() -> Int? {
        guard buffer.count >= 2 else { return nil }
        for i in 0..<(buffer.count - 1) where buffer[i] == CIVFrame.preamble && buffer[i + 1] == CIVFrame.preamble {
            return i
        }
        return nil
    }
}

extension String {
    init(format2 byte: UInt8) {
        let digits = Array("0123456789ABCDEF")
        self = String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
    }
}
