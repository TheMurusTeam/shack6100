import XCTest
@testable import ShackCore

final class ADIFLogTests: XCTestCase {
    private func qso(mode: String = "FT8") -> LoggedQSO {
        let on = Date(timeIntervalSince1970: 1_796_000_000)        // 2026-11-30 00:53:20 UTC
        return LoggedQSO(call: "dl2xyz", grid: "JO62", mode: mode, reportSent: "-12", reportReceived: "-08",
                         timeOn: on, timeOff: on.addingTimeInterval(75), frequency: 14_075_250,
                         myCall: "IK1ABC", myGrid: "JN45ab")
    }

    func testRecord() {
        let r = ADIFLog.record(qso())
        XCTAssertTrue(r.hasPrefix("<CALL:6>DL2XYZ <GRIDSQUARE:4>JO62 <MODE:3>FT8 <RST_SENT:3>-12 <RST_RCVD:3>-08 "))
        XCTAssertTrue(r.contains("<QSO_DATE:8>20261130 <TIME_ON:6>005320 "))
        XCTAssertTrue(r.contains("<TIME_OFF:6>005435 "))
        XCTAssertTrue(r.contains("<BAND:3>20m <FREQ:9>14.075250 "))
        XCTAssertTrue(r.contains("<STATION_CALLSIGN:6>IK1ABC <MY_GRIDSQUARE:6>JN45ab "))
        XCTAssertTrue(r.hasSuffix("<EOR>\n"))
        XCTAssertFalse(r.contains("SUBMODE"))
    }

    func testFT4IsAnMFSKSubmode() {
        let r = ADIFLog.record(qso(mode: "FT4"))
        XCTAssertTrue(r.contains("<MODE:4>MFSK <SUBMODE:3>FT4 "))
    }

    func testBand() {
        XCTAssertEqual(ADIFLog.band(for: 3_573_000), "80m")
        XCTAssertEqual(ADIFLog.band(for: 50_313_000), "6m")
        XCTAssertNil(ADIFLog.band(for: 27_265_000))
    }

    func testAppendMakesHeaderOnce() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("adif-\(UUID()).adi")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(ADIFLog.write(ADIFLog.record(qso()), to: url))
        XCTAssertTrue(ADIFLog.write(ADIFLog.record(qso()), to: url))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "<EOH>").count, 2)
        XCTAssertEqual(text.components(separatedBy: "<EOR>").count, 3)
        XCTAssertTrue(text.contains("<ADIF_VER:5>3.1.4"))
    }
}
