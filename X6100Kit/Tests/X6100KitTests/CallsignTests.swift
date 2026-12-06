import XCTest
@testable import X6100Kit

final class CallsignTests: XCTestCase {
    func testBase() {
        XCTAssertEqual(Callsign.base("ik1abc"), "IK1ABC")
        XCTAssertEqual(Callsign.base("IK1ABC/P"), "IK1ABC")
        XCTAssertEqual(Callsign.base("EA8/IK1ABC/QRP"), "IK1ABC")
        XCTAssertEqual(Callsign.base("W1AW,"), "W1AW")
        XCTAssertEqual(Callsign.base("<9A2XY>"), "9A2XY")
        XCTAssertEqual(Callsign.base("3DA0RU"), "3DA0RU")
        XCTAssertEqual(Callsign.base("A61BK"), "A61BK")
        for not in ["CQ", "JN45", "JN45AB", "5NN", "599", "RR73", "TEST", "<...>", "73", "ABC", "1234", "QRZ?"] {
            XCTAssertNil(Callsign.base(not), not)
        }
        XCTAssertEqual(Callsign.first(in: "CQ CQ DE IK1ABC IK1ABC K"), "IK1ABC")
        XCTAssertEqual(Callsign.first(in: "TU 5NN JN45"), nil)
        XCTAssertEqual(Callsign.qrzURL("IK1ABC")?.absoluteString, "https://www.qrz.com/db/IK1ABC")
    }
}
