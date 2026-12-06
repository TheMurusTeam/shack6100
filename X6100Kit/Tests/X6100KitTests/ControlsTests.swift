import XCTest
@testable import X6100Kit

final class ControlsTests: XCTestCase {
    func testFunctionCommandsAndReplies() {
        XCTAssertEqual(CIVCommand.readFunction(.noiseReduction).payload, [0x40])
        XCTAssertEqual(CIVCommand.setFunction(.preamp, true).payload, [0x02, 0x01])
        let reply = CIVFrame(to: 0xE0, from: 0xA4, command: 0x16, payload: [0x22, 0x01])
        XCTAssertEqual(CIVEvent(frame: reply), .function(.noiseBlanker, true))
        for f in RadioFunction.allCases {
            XCTAssertGreaterThanOrEqual(CIVCommand.readFunction(f).bytes.count, 7)
        }
    }

    func testLevelCommandsAndReplies() {
        // 14 02 01 28 = RF gain 128 (BCD, most significant first)
        XCTAssertEqual(CIVCommand.setLevel(.rfGain, 128).payload, [0x02, 0x01, 0x28])
        let reply = CIVFrame(to: 0xE0, from: 0xA4, command: 0x14, payload: [0x03, 0x02, 0x55])
        XCTAssertEqual(CIVEvent(frame: reply), .level(.squelch, 255))
        XCTAssertGreaterThanOrEqual(CIVCommand.readLevel(.squelch).bytes.count, 7)
    }

    /// TX power: every tenth of a watt survives the firmware's round trip
    /// (it keeps watts as a float: set w = v × 10 / 255, read round(w × 25.5)).
    func testPowerRoundTripThroughFirmware() {
        XCTAssertEqual(RadioLevel.rfPower.range, 1 ... 100)
        for p in 1...100 {
            let sent = RadioLevel.rfPower.civValue(percent: p)
            let watts = Double(sent) * 10 / 255
            XCTAssertEqual(watts, Double(p) / 10, accuracy: 0.05, "watts \(p)")
            let read = Int((watts * 255 / 10).rounded())
            XCTAssertEqual(RadioLevel.rfPower.percent(civValue: read), p, "read \(p)")
        }
        XCTAssertEqual(RadioLevel.rfPower.civValue(percent: 0), RadioLevel.rfPower.civValue(percent: 1))
        XCTAssertEqual(CIVEvent(frame: CIVFrame(to: 0xE0, from: 0xA4, command: 0x14, payload: [0x0A, 0x01, 0x28])), .level(.rfPower, 128))
    }

    /// Every percent must survive the firmware's round trip:
    /// set: percent = value * 100 / 255; read: value = percent * 255 / 100.
    func testPercentRoundTripThroughFirmware() {
        for p in 0...100 {
            let sent = RadioLevel.civValue(percent: p)
            let stored = sent * 100 / 255                 // firmware set
            XCTAssertEqual(stored, p, "set \(p)")
            let read = stored * 255 / 100                 // firmware read
            XCTAssertEqual(RadioLevel.percent(civValue: read), p, "read \(p)")
        }
    }
}
