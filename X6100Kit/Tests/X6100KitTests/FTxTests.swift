import XCTest
@testable import X6100Kit

final class FTxTests: XCTestCase {
    func testSlots() {
        // 12:00:00 UTC on some day, then into the minute.
        let minute = 1_795_000_020.0 - 1_795_000_020.0.truncatingRemainder(dividingBy: 60)
        XCTAssertEqual(FTxProtocol.ft8.slot(at: minute + 3).secondsInto, 3, accuracy: 1e-9)
        XCTAssertFalse(FTxProtocol.ft8.slot(at: minute + 3).isOdd)
        XCTAssertTrue(FTxProtocol.ft8.slot(at: minute + 16).isOdd)
        XCTAssertFalse(FTxProtocol.ft8.slot(at: minute + 31).isOdd)
        XCTAssertEqual(FTxProtocol.ft4.slot(at: minute + 8).secondsInto, 0.5, accuracy: 1e-9)
        XCTAssertTrue(FTxProtocol.ft4.slot(at: minute + 8).isOdd)
        XCTAssertTrue(FTxProtocol.ft2.slot(at: minute + 4).isOdd)
        XCTAssertEqual(FTxProtocol.ft2.slotStart(at: minute + 8), minute + 7.5, accuracy: 1e-9)
    }

    func testBands() {
        XCTAssertEqual(FTx.bands(for: .ft8).first { $0.name == "20m" }?.dialHz, 14_074_000)
        XCTAssertEqual(FTx.bands(for: .ft2).first { $0.name == "80m" }?.dialHz, 3_578_000)
        XCTAssertNil(FTx.bands(for: .ft4).first { $0.name == "160m" })
        XCTAssertEqual(FTx.closestBand(to: 7_074_100, for: .ft8)?.name, "40m")
        XCTAssertEqual(FTx.closestBand(to: 14_200_000, for: .ft4)?.name, "20m")
        XCTAssertNil(FTx.closestBand(to: 145_000_000, for: .ft8))
    }

    func testTXClamp() {
        XCTAssertEqual(FTx.clampTX(100, for: .ft8), 200)
        XCTAssertEqual(FTx.clampTX(2990, for: .ft8), 2950)
        XCTAssertEqual(FTx.clampTX(2990, for: .ft2), 2833)
        XCTAssertEqual(FTx.clampTX(1500, for: .ft4), 1500)
    }

    func testFFTSize() {
        XCTAssertEqual(AudioWaterfall.fftSize(columns: 100, sampleRate: 16_000, span: 2800), 1024)
        XCTAssertEqual(AudioWaterfall.fftSize(columns: 900, sampleRate: 16_000, span: 2800), 8192)
        XCTAssertEqual(AudioWaterfall.fftSize(columns: 5000, sampleRate: 16_000, span: 2800), 8192)
    }

    /// A tone shows up in its column, well above the noise; rows come at
    /// 15 a second.
    func testWaterfallTone() {
        let wf = AudioWaterfall(low: 200, high: 3000, columns: 280)   // 10 Hz a column
        var rng = SystemRandomNumberGenerator()
        var rows: [AudioWaterfall.Row] = []
        let chunk = 320
        for c in 0..<(16_000 * 3 / chunk) {
            let samples: [Int16] = (0..<chunk).map { i in
                let t = Double(c * chunk + i) / 16_000
                let tone = 3000 * sin(2 * Double.pi * 1505 * t)
                return Int16(tone + Double(Int.random(in: -300...300, using: &rng)))
            }
            rows += wf.process(samples, endTime: 1000 + Double((c + 1) * chunk) / 16_000)
        }
        XCTAssertEqual(rows.count, 45, accuracy: 1)
        let last = rows.last!.values
        XCTAssertEqual(last.count, 280)
        let peak = last.indices.max { last[$0] < last[$1] }!
        XCTAssertEqual(peak, 130, accuracy: 1)     // (1505 - 200) / 10
        XCTAssertGreaterThan(last[peak], 0.9)
        XCTAssertLessThan(last[20], 0.4)
        // Times go up by 1/15 s.
        XCTAssertEqual(rows[11].time - rows[10].time, 1.0 / 15, accuracy: 0.001)
    }
}
