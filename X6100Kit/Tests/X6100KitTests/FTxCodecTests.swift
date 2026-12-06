import XCTest
@testable import X6100Kit

final class FTxCodecTests: XCTestCase {
    /// One slot at 16 kHz with `message` starting 0.5 s + `dt` in, at
    /// `frequency`, in Gaussian noise for an SNR (2500 Hz) of `snr` dB.
    private func slot(_ p: FTxProtocol, _ messages: [(String, Double)], snr: Double, dt: Double = 0) -> [Float] {
        let rate = 16_000
        var x = [Float](repeating: 0, count: Int(p.slotSeconds * Double(rate)))
        // Noise: sigma over 8 kHz, so 2500 Hz holds sigma^2 * 2500/8000.
        let signalPower = 0.5 * 0.1 * 0.1
        let noisePower2500 = signalPower / pow(10, snr / 10)
        let sigma = (noisePower2500 * 8000 / 2500).squareRoot()
        var rng = SystemRandomNumberGenerator()
        for i in x.indices {
            // Box–Muller
            let u1 = Double.random(in: 1e-12..<1, using: &rng), u2 = Double.random(in: 0..<1, using: &rng)
            x[i] = Float(sigma * (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2))
        }
        for (text, f) in messages {
            let audio = FTxModulator.audio(for: text, protocol: p, frequency: f, sampleRate: rate)!
            let start = Int((0.5 + dt) * Double(rate))
            for (i, v) in audio.enumerated() where start + i < x.count { x[start + i] += 0.1 * v }
        }
        return x
    }

    func testFT8() {
        let x = slot(.ft8, [("CQ IK1ABC JN45", 1200), ("IK1ABC DL2XYZ JO62", 1800)], snr: -12, dt: 0.2)
        let d = FTxCodec.decode(x, sampleRate: 16_000, protocol: .ft8)
        XCTAssertEqual(Set(d.map(\.text)), ["CQ IK1ABC JN45", "IK1ABC DL2XYZ JO62"])
        let cq = d.first { $0.text.hasPrefix("CQ") }!
        XCTAssertEqual(Double(cq.frequency), 1200, accuracy: 4)
        XCTAssertEqual(cq.dt, 0.2, accuracy: 0.1)
        XCTAssertEqual(Double(cq.snr), -12, accuracy: 5)
    }

    /// The receiver gives the decoder 1 s before the slot too: FT4 and FT2
    /// signals up to 1.5 s early (ft8_lib alone: 0.48 / 0.24 s) and late
    /// ones up to the decode time are found.
    func testEarlyAndLate() {
        let rate = 16_000
        for (p, dts) in [(FTxProtocol.ft4, [-1.5, -1.0, 0.0, 1.0]), (.ft2, [-1.0, 0.0, 0.5]), (.ft8, [-1.5, 1.5])] {
            for dt in dts {
                let pre = FTxReceiver.preRoll
                var x = [Float](repeating: 0, count: Int((p.slotSeconds + pre) * Double(rate)))
                for i in x.indices { x[i] = Float.random(in: -0.02...0.02) }
                let a = FTxModulator.audio(for: "CQ IK1ABC JN45", protocol: p, frequency: 1000, sampleRate: rate)!
                let start = Int((pre + 0.5 + dt) * Double(rate))
                let cut = Int((pre + FTxReceiver.decodeTime(p)) * Double(rate))
                for (i, v) in a.enumerated() where start + i >= 0 && start + i < min(x.count, cut) { x[start + i] += 0.05 * v }
                let d = FTxCodec.decode(Array(x.prefix(cut)), sampleRate: rate, protocol: p)
                XCTAssertEqual(d.first?.text, "CQ IK1ABC JN45", "\(p.name) dt \(dt)")
                XCTAssertEqual(d.first.map { $0.dt - pre } ?? 99, dt, accuracy: 0.1)
            }
        }
    }

    func testFT4() {
        let x = slot(.ft4, [("CQ IK1ABC JN45", 1000)], snr: -8)
        let d = FTxCodec.decode(x, sampleRate: 16_000, protocol: .ft4)
        XCTAssertEqual(d.map(\.text), ["CQ IK1ABC JN45"])
        XCTAssertEqual(Double(d[0].frequency), 1000, accuracy: 12)
        XCTAssertEqual(d[0].dt, 0, accuracy: 0.05)
    }

    func testFT2() {
        let x = slot(.ft2, [("CQ IK1ABC JN45", 1500)], snr: -5)
        let d = FTxCodec.decode(x, sampleRate: 16_000, protocol: .ft2)
        XCTAssertEqual(d.map(\.text), ["CQ IK1ABC JN45"])
        XCTAssertEqual(Double(d[0].frequency), 1500, accuracy: 25)
        XCTAssertEqual(d[0].dt, 0, accuracy: 0.05)
    }

    func testFT2IsNotFT4() {
        // The same message as FT4 at FT2 speed must not decode as FT4.
        let x = slot(.ft2, [("CQ IK1ABC JN45", 1500)], snr: 0)
        XCTAssertTrue(FTxCodec.decode(x + [Float](repeating: 0, count: 64_000), sampleRate: 16_000, protocol: .ft4).isEmpty)
    }

    func testBadText() {
        XCTAssertNil(FTxCodec.tones(for: "THIS IS NOT A VALID FT8 MESSAGE AT ALL", protocol: .ft8))
        XCTAssertEqual(FTxCodec.tones(for: "CQ IK1ABC JN45", protocol: .ft8)?.count, 79)
        XCTAssertEqual(FTxCodec.tones(for: "CQ IK1ABC JN45", protocol: .ft2)?.count, 105)
        XCTAssertEqual(FTxCodec.signalSeconds(.ft2), 2.52, accuracy: 0.001)
    }
}
