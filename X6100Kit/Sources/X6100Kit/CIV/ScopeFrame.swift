// Spectrum scope wave data (CI-V 27 00).
//
// Layout of the payload after the 27 command byte, as built by
// scope_streamer_push_data() in the firmware:
//
//   00          sub-command (wave data)
//   00          receiver (main)
//   cc          division number of this packet, BCD (01..)
//   mm          total divisions, BCD (01 over the LAN, 11 over USB)
//   -- only in division 01: --
//   md          scope mode: 00 center, 01 fixed, 02 scroll-C, 03 scroll-F
//   f1 x5       center mode: center freq; other modes: lower edge (BCD)
//   f2 x5       center mode: half span;   other modes: upper edge (BCD)
//   or          00 in range, 01 out of range
//   -- then --
//   data...     amplitude bins, 0..200 (475 bins on the X6100)
//
// Over the LAN everything comes in a single division. Over USB serial an
// IC-705 splits it into 11 packets; the assembler handles both.

public struct ScopeFrame: Equatable, Sendable {
    public enum Mode: UInt8, Sendable { case center = 0, fixed = 1, scrollCenter = 2, scrollFixed = 3 }

    public var mode: Mode
    public var lowerEdge: Int
    public var upperEdge: Int
    public var outOfRange: Bool
    /// Amplitudes, 0...200.
    public var values: [UInt8]

    public static let maxValue: UInt8 = 200

    public var span: Int { upperEdge - lowerEdge }
    public var center: Int { (lowerEdge + upperEdge) / 2 }

    /// Frequency at the center of bin `index`.
    public func frequency(ofBin index: Int) -> Double {
        guard !values.isEmpty else { return Double(center) }
        let binWidth = Double(span) / Double(values.count)
        return Double(lowerEdge) + (Double(index) + 0.5) * binWidth
    }

    public init(mode: Mode, lowerEdge: Int, upperEdge: Int, outOfRange: Bool, values: [UInt8]) {
        self.mode = mode
        self.lowerEdge = lowerEdge
        self.upperEdge = upperEdge
        self.outOfRange = outOfRange
        self.values = values
    }
}

public struct ScopeAssembler: Sendable {
    private struct Header {
        var mode: ScopeFrame.Mode
        var lower: Int
        var upper: Int
        var outOfRange: Bool
    }

    private var header: Header?
    private var values: [UInt8] = []
    private var expectedDivision = 1

    public init() {}

    /// Feed the payload of a 27 00 frame (starting with the 00 sub-command).
    /// Returns a frame when one is complete.
    public mutating func process(_ payload: [UInt8]) -> ScopeFrame? {
        guard payload.count >= 4, payload[0] == 0x00,
              let division = BCD.decodeByte(payload[2]),
              let divisions = BCD.decodeByte(payload[3]),
              division >= 1, divisions >= 1, division <= divisions
        else { return nil }

        var rest = payload[4...]

        if division == 1 {
            guard rest.count >= 12,
                  let mode = ScopeFrame.Mode(rawValue: rest[rest.startIndex]),
                  let f1 = BCD.decodeLE(rest.dropFirst(1).prefix(5)),
                  let f2 = BCD.decodeLE(rest.dropFirst(6).prefix(5))
            else { reset(); return nil }
            let outOfRange = rest[rest.startIndex + 11] != 0
            let (lower, upper) = mode == .center ? (f1 - f2, f1 + f2) : (f1, f2)
            header = Header(mode: mode, lower: lower, upper: upper, outOfRange: outOfRange)
            values.removeAll(keepingCapacity: true)
            rest = rest.dropFirst(12)
        } else if division != expectedDivision || header == nil {
            // Lost a division: drop this sweep and wait for the next 01.
            reset()
            return nil
        }

        values.append(contentsOf: rest.map { min($0, ScopeFrame.maxValue) })
        expectedDivision = division + 1

        guard division == divisions, let h = header else { return nil }
        let frame = ScopeFrame(mode: h.mode, lowerEdge: h.lower, upperEdge: h.upper,
                               outOfRange: h.outOfRange, values: values)
        reset()
        return frame
    }

    private mutating func reset() {
        header = nil
        values.removeAll(keepingCapacity: true)
        expectedDivision = 1
    }
}
