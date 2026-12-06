import XCTest
@testable import X6100Kit

final class MeterTests: XCTestCase {
    func testSMeterReplyDecoding() {
        // val 041 = 0.75 * -73 + 96 (S9), as to_bcd_be(bcd, val, 3) sends it: 00 41
        let s9 = CIVFrame(to: 0xE0, from: 0xA4, command: 0x15, payload: [0x02, 0x00, 0x41])
        XCTAssertEqual(CIVEvent(frame: s9), .sMeter(41))
        XCTAssertEqual(BCD.decodeBE([0x01, 0x20]), 120)
        XCTAssertGreaterThanOrEqual(CIVCommand.readSMeter().bytes.count, 7)
    }

    func testSMeterScaleMatchesFirmware() {
        XCTAssertEqual(SMeter.dBm(fromCIV: 41), -73.33, accuracy: 0.01)          // S9
        XCTAssertEqual(SMeter.dBm(fromCIV: 5), -121.33, accuracy: 0.01)          // S1
        XCTAssertEqual(SMeter.dBm(fromCIV: 0), SMeter.floor)
        XCTAssertEqual(SMeter.dBm(fromCIV: 250), SMeter.floor)                   // wrapped negative
        XCTAssertEqual(SMeter.label(dBm: -73), "S9")
        XCTAssertEqual(SMeter.label(dBm: -85), "S7")
        XCTAssertEqual(SMeter.label(dBm: -121), "S1")
        XCTAssertEqual(SMeter.label(dBm: -53), "S9+20")
    }
}
