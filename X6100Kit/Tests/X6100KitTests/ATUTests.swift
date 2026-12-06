import XCTest
@testable import X6100Kit

final class ATUTests: XCTestCase {
    private func frame(_ bytes: [UInt8]) -> CIVFrame {
        var parser = CIVStreamParser()
        return parser.feed(bytes)[0]
    }

    func testCommands() {
        XCTAssertEqual(CIVCommand.readATU().bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x7E, 0x06, 0xFD])
        XCTAssertEqual(CIVCommand.setATU(true).bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x1C, 0x01, 0x01, 0xFD])
        XCTAssertEqual(CIVCommand.setATU(false).bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x1C, 0x01, 0x00, 0xFD])
    }

    func testDecode() {
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x06, 0x01, 0x01, 0xFD])),
                       .atu(ATUState(isOn: true, isTuned: true)))
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x06, 0x01, 0x00, 0xFD])),
                       .atu(ATUState(isOn: true, isTuned: false)))
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x06, 0x00, 0x00, 0xFD])),
                       .atu(ATUState(isOn: false, isTuned: false)))
        if case .atu = CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x06, 0x02, 0x00, 0xFD])) { XCTFail("02 accepted") }
        // 1C 01 is not a PTT state.
        if case .transmitting = CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x1C, 0x01, 0x01, 0xFD])) { XCTFail("1C 01 as PTT") }
    }

    func testOffIsNeverTuned() {
        XCTAssertFalse(ATUState(isOn: false, isTuned: true).isTuned)
    }
}
