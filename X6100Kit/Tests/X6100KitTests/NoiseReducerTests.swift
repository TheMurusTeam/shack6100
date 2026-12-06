import XCTest
import WDSPDenoiser
@testable import X6100Kit

final class NoiseReducerTests: XCTestCase {
    func testFFTRoundTrip() {
        let fft = RadixFFT(size: 512)
        var re = (0..<512).map { sin(Double($0) * 0.3) + 0.2 * cos(Double($0) * 1.7) }
        var im = [Double](repeating: 0, count: 512)
        let original = re
        fft.forward(&re, &im)
        fft.inverse(&re, &im)
        for i in 0..<512 { XCTAssertEqual(re[i], original[i], accuracy: 1e-9) }
    }

    func testModelLoads() {
        let nr = NeuralNoiseReducer()
        XCTAssertTrue(nr.isReady)
        XCTAssertEqual(nr.delay, 512)
        XCTAssertEqual(nr.reductionDB, 40)
        nr.reductionDB = 80
        XCTAssertEqual(nr.reductionDB, 50)
    }

    func testOutputLengthFollowsInput() {
        let nr = NeuralNoiseReducer()
        var total = 0
        for size in [100, 320, 7, 513, 1000] {
            total += nr.process([Int16](repeating: 100, count: size)).count
        }
        // Whole hops come out; the rest waits for the next call.
        XCTAssertEqual(total, (100 + 320 + 7 + 513 + 1000) / 256 * 256)
    }

    private func rms(_ a: ArraySlice<Float>) -> Double {
        (a.reduce(0) { $0 + Double($1 * $1) } / Double(a.count)).squareRoot()
    }

    /// Steady hiss alone comes down a lot, and more with a bigger reduction.
    func testLowersNoise() {
        var rng = SystemRandomNumberGenerator()
        let rate = NeuralNoiseReducer.sampleRate
        var x = [Float](repeating: 0, count: rate * 4)
        for i in x.indices { x[i] = Float.random(in: -0.1...0.1, using: &rng) }
        func drop(_ db: Double) -> Double {
            let nr = NeuralNoiseReducer(reductionDB: db)
            let y = nr.process(x)
            return 20 * log10(rms(x[(rate * 2)..<(rate * 3)]) / rms(y[(rate * 2 + nr.delay)..<(rate * 3 + nr.delay)]))
        }
        let light = drop(10), strong = drop(40)
        XCTAssertGreaterThan(light, 5, "10 dB setting lowered noise by \(light) dB")
        XCTAssertLessThan(light, 14)
        XCTAssertGreaterThan(strong, 15, "40 dB setting lowered noise by \(strong) dB")
    }

    /// With no reduction allowed the audio comes through almost unchanged.
    func testZeroReductionIsNearlyTransparent() {
        var x = [Float](repeating: 0, count: 16_000)
        for i in x.indices { x[i] = Float(sin(Double(i) * 0.15)) * 0.2 + Float(i % 7) * 0.002 }
        let nr = NeuralNoiseReducer(reductionDB: 0)
        let y = nr.process(x)
        let change = 20 * log10(rms(y[(4000 + nr.delay)..<(15_000)]) / rms(x[4000..<(15_000 - nr.delay)]))
        XCTAssertEqual(change, 0, accuracy: 3, "level changed by \(change) dB")
    }
}
