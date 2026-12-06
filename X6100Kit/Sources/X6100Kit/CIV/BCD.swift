// Icom BCD helpers.
//
// Frequencies travel as 5 bytes / 10 digits, least significant byte first
// (byte 0 = 10 Hz and 1 Hz digits). This matches to_bcd()/from_bcd() in the
// firmware (src/cat/civ_processor.cpp).

public enum BCD {
    /// Encodes `value` as `digits` BCD digits, least significant byte first.
    public static func encodeLE(_ value: Int, digits: Int = 10) -> [UInt8] {
        precondition(value >= 0, "BCD values are unsigned")
        var v = value
        var out = [UInt8](repeating: 0, count: (digits + 1) / 2)
        for i in 0..<out.count {
            let lo = UInt8(v % 10); v /= 10
            let hi = UInt8(v % 10); v /= 10
            out[i] = lo | (hi << 4)
        }
        return out
    }

    /// Encodes `value` as `digits` BCD digits, most significant byte first
    /// (meters, levels, filter edges: 2950 -> 29 50).
    public static func encodeBE(_ value: Int, digits: Int) -> [UInt8] {
        encodeLE(value, digits: digits).reversed()
    }

    /// Decodes BCD bytes, least significant byte first. Returns nil if a
    /// nibble is not a decimal digit.
    public static func decodeLE<C: Collection>(_ bytes: C) -> Int? where C.Element == UInt8 {
        var result = 0
        for b in bytes.reversed() {
            let hi = Int(b >> 4), lo = Int(b & 0x0F)
            guard hi < 10, lo < 10 else { return nil }
            result = result * 100 + hi * 10 + lo
        }
        return result
    }

    /// Decodes BCD bytes, most significant byte first (meter values:
    /// 01 20 -> 120).
    public static func decodeBE<C: Collection>(_ bytes: C) -> Int? where C.Element == UInt8 {
        decodeLE(bytes.reversed())
    }

    /// Decodes a single BCD byte (e.g. 0x11 -> 11), as used for the scope
    /// division counters.
    public static func decodeByte(_ b: UInt8) -> Int? {
        let hi = Int(b >> 4), lo = Int(b & 0x0F)
        guard hi < 10, lo < 10 else { return nil }
        return hi * 10 + lo
    }
}
