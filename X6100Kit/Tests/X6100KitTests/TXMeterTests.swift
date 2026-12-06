import XCTest
@testable import X6100Kit

final class TXMeterTests: XCTestCase {
    private func frame(_ bytes: [UInt8]) -> CIVFrame {
        var parser = CIVStreamParser()
        return parser.feed(bytes)[0]
    }

    func testCommand() {
        XCTAssertEqual(CIVCommand.readTXMeter().bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x7E, 0x04, 0xFD])
    }

    func testDecode() {
        // TX, 4.8 W, SWR 1.35, ALC 2.5
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x04, 0x01, 0x00, 0x48, 0x01, 0x35, 0x00, 0x25, 0xFD])
        XCTAssertEqual(CIVEvent(frame: f), .txMeter(TXMeter(isTransmitting: true, power: 4.8, swr: 1.35, alc: 2.5)))
    }

    func testDecodeRXZeros() {
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFD])
        XCTAssertEqual(CIVEvent(frame: f), .txMeter(TXMeter(isTransmitting: false, power: 0, swr: 0, alc: 0)))
    }

    func testBadFlagIsOther() {
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x04, 0x02, 0x00, 0x48, 0x01, 0x35, 0x00, 0x25, 0xFD])
        if case .txMeter = CIVEvent(frame: f) { XCTFail("TX = 02 accepted") }
    }
}

final class BusyTests: XCTestCase {
    private func frame(_ bytes: [UInt8]) -> CIVFrame {
        var parser = CIVStreamParser()
        return parser.feed(bytes)[0]
    }

    func testCommand() {
        XCTAssertEqual(CIVCommand.readBusy().bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x7E, 0x05, 0xFD])
    }

    func testDecode() {
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x05, 0x01, 0xFD])), .busy(true))
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x05, 0x00, 0xFD])), .busy(false))
        if case .busy = CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x05, 0x02, 0xFD])) { XCTFail("02 accepted") }
    }
}
