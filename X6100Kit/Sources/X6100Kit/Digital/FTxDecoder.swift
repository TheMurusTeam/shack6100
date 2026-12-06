import FT8Lib

/// A message decoded in one slot.
public struct FTxDecode: Sendable, Equatable {
    /// The message as WSJT-X shows it ("CQ IK1ABC JN45").
    public let text: String
    /// dB in 2500 Hz.
    public let snr: Int
    /// Time offset (s): 0 when the signal started 0.5 s into the slot.
    public let dt: Double
    /// Lowest tone (Hz audio).
    public let frequency: Int

    public init(text: String, snr: Int, dt: Double, frequency: Int) {
        self.text = text
        self.snr = snr
        self.dt = dt
        self.frequency = frequency
    }
}

/// FT8/FT4/FT2 decoding and encoding with ft8_lib (see FT8Lib).
///
/// Not thread-safe: ft8_lib keeps one table of the callsigns heard (for the
/// <...> hashes), so use it from one queue.
public enum FTxCodec {
    /// Transmissions start this far into the slot (as WSJT-X): DT 0.
    public static let startOffset = 0.5

    static func libProtocol(_ p: FTxProtocol) -> Int32 {
        switch p {
        case .ft8: return Int32(FTX_FT8)
        case .ft4: return Int32(FTX_FT4)
        case .ft2: return Int32(FTX_FT2)
        }
    }

    /// Decodes one slot of audio, starting at the start of the slot.
    public static func decode(_ samples: [Float], sampleRate: Int, protocol p: FTxProtocol,
                              low: Int = FTx.shownLow, high: Int = FTx.shownHigh,
                              ldpcIterations: Int = 25) -> [FTxDecode] {
        var out = [ftx_decoded_t](repeating: ftx_decoded_t(), count: 100)
        let n = samples.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                ftx_decode_slot(libProtocol(p), Int32(sampleRate), s.baseAddress, Int32(s.count),
                                Float(low), Float(high), Int32(ldpcIterations), o.baseAddress, Int32(o.count))
            }
        }
        return out.prefix(Int(n)).map { d in
            let text = withUnsafeBytes(of: d.text) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            return FTxDecode(text: text.trimmedSpaces,
                             snr: Int(d.snr.rounded()),
                             dt: Double(d.time_sec) - startOffset,
                             frequency: Int(d.freq_hz.rounded()))
        }
    }

    /// Once a slot: callsigns not heard for `maxAge` slots are forgotten.
    public static func ageCallsigns(maxAge: Int = 10) {
        ftx_hashtable_age(Int32(maxAge))
    }

    /// The station's own call, so messages to it with a hashed call can be
    /// read.
    public static func remember(callsign: String) {
        guard !callsign.isEmpty else { return }
        ftx_hashtable_remember(callsign)
    }

    /// True if `call` goes in standard messages as it is; false for
    /// non-standard calls (1KO125, PJ4/K1ABC…), which travel as type 4
    /// messages or as a hash.
    public static func isStandard(call: String) -> Bool {
        ftx_call_is_standard(call.uppercased()) != 0
    }

    /// The tones of a message (nil: it cannot be encoded).
    public static func tones(for text: String, protocol p: FTxProtocol) -> [UInt8]? {
        var tones = [UInt8](repeating: 0, count: 105)
        let n = tones.withUnsafeMutableBufferPointer { ftx_encode_tones(libProtocol(p), text.uppercased(), $0.baseAddress) }
        return n > 0 ? Array(tones.prefix(Int(n))) : nil
    }

    /// Seconds per symbol.
    public static func symbolPeriod(_ p: FTxProtocol) -> Double { Double(ftx_symbol_period(libProtocol(p))) }

    /// Length of a transmission (s).
    public static func signalSeconds(_ p: FTxProtocol) -> Double {
        Double(ftx_num_tones(libProtocol(p))) * symbolPeriod(p)
    }
}

extension String {
    /// Without leading and trailing spaces (no Foundation in the kit).
    var trimmedSpaces: String {
        var s = Substring(self)
        while s.first == " " { s.removeFirst() }
        while s.last == " " { s.removeLast() }
        return String(s)
    }
}
