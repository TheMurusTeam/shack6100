import XCTest
@testable import X6100Kit

final class StationTests: XCTestCase {
    private func frame(_ bytes: [UInt8]) -> CIVFrame {
        var parser = CIVStreamParser()
        return parser.feed(bytes)[0]
    }

    func testReadStationCommand() {
        XCTAssertEqual(CIVCommand.readStation(.callsign).bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x7E, 0x03, 0x00, 0xFD])
        XCTAssertEqual(CIVCommand.readStation(.name).bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x7E, 0x03, 0x03, 0xFD])
    }

    func testDecodeCallsign() {
        // IK1ABC
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x03, 0x00, 0x49, 0x4B, 0x31, 0x41, 0x42, 0x43, 0xFD])
        XCTAssertEqual(CIVEvent(frame: f), .station(.callsign, "IK1ABC"))
    }

    func testDecodeEmptyField() {
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x03, 0x02, 0xFD])
        XCTAssertEqual(CIVEvent(frame: f), .station(.qth, ""))
    }

    func testDecodeUTF8() {
        // "Niccolò": ò is C3 B2
        let bytes: [UInt8] = Array("Niccolò".utf8)
        XCTAssertEqual(bytes.suffix(2), [0xC3, 0xB2])
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x03, 0x03] + bytes + [0xFD])
        XCTAssertEqual(CIVEvent(frame: f), .station(.name, "Niccolò"))
    }

    func testUnknownFieldIsOther() {
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x03, 0x04, 0x41, 0xFD])
        if case .station = CIVEvent(frame: f) { XCTFail("field 04 accepted") }
    }

    func testFieldsAndLog() {
        var s = StationInfo()
        s[.callsign] = "IK1ABC"
        s[.locator] = "JN45"
        s[.name] = "Mario"
        XCTAssertEqual(s.callsign, "IK1ABC")
        XCTAssertEqual(s.logDescription, "call=IK1ABC loc=JN45 qth=(empty) name=Mario")
    }
}
