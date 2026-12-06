#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The audio of an FT8/FT4/FT2 transmission: GFSK as WSJT-X makes it
/// (ported from ft8_lib's gen_ft8.c, MIT). The first and last symbols are
/// ramped so the transmission starts and ends without clicks.
public enum FTxModulator {
    /// Gaussian smoothing (BT): 2 for FT8, 1 for FT4 and FT2.
    static func symbolBT(_ p: FTxProtocol) -> Double { p == .ft8 ? 2 : 1 }

    /// `text` encoded and modulated, lowest tone at `frequency` Hz, peak
    /// amplitude 1. Nil if the text is not a valid message.
    public static func audio(for text: String, protocol p: FTxProtocol, frequency: Double,
                             sampleRate: Int = 16_000) -> [Float]? {
        guard let tones = FTxCodec.tones(for: text, protocol: p) else { return nil }
        return synthesize(tones: tones, protocol: p, frequency: frequency, sampleRate: sampleRate)
    }

    public static func synthesize(tones: [UInt8], protocol p: FTxProtocol, frequency f0: Double,
                                  sampleRate: Int) -> [Float] {
        let period = FTxCodec.symbolPeriod(p)
        let perSymbol = Int(0.5 + Double(sampleRate) * period)
        let nSym = tones.count
        let nWave = nSym * perSymbol
        guard nSym > 0, perSymbol > 0 else { return [] }

        // Gaussian pulse, 3 symbols long.
        let k = Double.pi * (2 / log(2.0)).squareRoot()
        let bt = symbolBT(p)
        let pulse: [Double] = (0..<(3 * perSymbol)).map { i in
            let t = Double(i) / Double(perSymbol) - 1.5
            return (erf(k * bt * (t + 0.5)) - erf(k * bt * (t - 0.5))) / 2
        }

        // Phase increments, one dummy symbol before and after.
        let peak = 2 * Double.pi / Double(perSymbol)
        var dphi = [Double](repeating: 2 * Double.pi * f0 / Double(sampleRate), count: nWave + 2 * perSymbol)
        for i in 0..<nSym {
            let start = i * perSymbol
            let tone = Double(tones[i])
            for j in 0..<(3 * perSymbol) { dphi[start + j] += peak * tone * pulse[j] }
        }
        for j in 0..<(2 * perSymbol) {
            dphi[j] += peak * pulse[j + perSymbol] * Double(tones[0])
            dphi[j + nSym * perSymbol] += peak * pulse[j] * Double(tones[nSym - 1])
        }

        var out = [Float](repeating: 0, count: nWave)
        var phi = 0.0
        for i in 0..<nWave {
            out[i] = Float(sin(phi))
            phi = (phi + dphi[i + perSymbol]).truncatingRemainder(dividingBy: 2 * Double.pi)
        }
        let ramp = perSymbol / 8
        for i in 0..<ramp {
            let env = Float((1 - cos(2 * Double.pi * Double(i) / Double(2 * ramp))) / 2)
            out[i] *= env
            out[nWave - 1 - i] *= env
        }
        return out
    }
}
