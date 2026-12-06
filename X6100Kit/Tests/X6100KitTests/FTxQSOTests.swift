import XCTest
@testable import X6100Kit

final class FTxQSOTests: XCTestCase {
    private func m(_ t: String) -> FTxMessage { FTxMessage(t) }

    func testReport() {
        XCTAssertEqual(FTxQSO.report(-7), "-07")
        XCTAssertEqual(FTxQSO.report(12), "+12")
        XCTAssertEqual(FTxQSO.report(0), "+00")
        XCTAssertEqual(FTxQSO.report(-40), "-30")
    }

    /// I answer a CQ: Tx1, report → R-report, RR73 → 73, done.
    func testAnsweringCQ() {
        var q = FTxQSO(myCall: "IK1ABC", myGrid: "JN45ab")
        q.answer(m("CQ DL2XYZ JO62"), snr: -12, odd: false)
        XCTAssertEqual(q.step, .tx1)
        XCTAssertTrue(q.txOdd)
        XCTAssertEqual(q.currentText, "DL2XYZ IK1ABC JN45")
        XCTAssertTrue(q.sent())

        XCTAssertTrue(q.heard(m("IK1ABC DL2XYZ -08"), snr: -11, odd: false, auto: true))
        XCTAssertEqual(q.currentText, "DL2XYZ IK1ABC R-12")
        XCTAssertTrue(q.sent())

        XCTAssertTrue(q.heard(m("IK1ABC DL2XYZ RR73"), snr: -11, odd: false, auto: true))
        XCTAssertEqual(q.currentText, "DL2XYZ IK1ABC 73")
        XCTAssertFalse(q.sent())
        XCTAssertTrue(q.isFinished)
        XCTAssertEqual(q.reportReceived, "-08")
    }

    func testReportReceived() {
        XCTAssertEqual(FTxQSO.report(in: m("IK1ABC DL2XYZ -08")), "-08")
        XCTAssertEqual(FTxQSO.report(in: m("IK1ABC DL2XYZ R+05")), "+05")
        XCTAssertNil(FTxQSO.report(in: m("IK1ABC DL2XYZ RR73")))
        XCTAssertNil(FTxQSO.report(in: m("IK1ABC DL2XYZ JO62")))
        var q = FTxQSO(myCall: "IK1ABC", myGrid: "JN45")
        q.callCQ(odd: false)
        q.heard(m("IK1ABC F4XYZ JN18"), snr: 3, odd: true, auto: true)
        XCTAssertNil(q.reportReceived)
        q.heard(m("IK1ABC F4XYZ R-14"), snr: 3, odd: true, auto: true)
        XCTAssertEqual(q.reportReceived, "-14")
        q.callCQ(odd: false)
        XCTAssertNil(q.reportReceived)
    }

    /// I call CQ: someone answers with a grid → report; R-report → RR73, done.
    func testCallingCQ() {
        var q = FTxQSO(myCall: "IK1ABC", myGrid: "JN45")
        q.callCQ(odd: false)
        XCTAssertEqual(q.currentText, "CQ IK1ABC JN45")
        XCTAssertFalse(q.heard(m("CQ F4XYZ JN18"), snr: 0, odd: true, auto: true))
        XCTAssertTrue(q.heard(m("IK1ABC F4XYZ JN18"), snr: 3, odd: true, auto: true))
        XCTAssertEqual(q.dxCall, "F4XYZ")
        XCTAssertEqual(q.dxGrid, "JN18")
        XCTAssertFalse(q.txOdd)
        XCTAssertEqual(q.currentText, "F4XYZ IK1ABC +03")
        XCTAssertTrue(q.sent())
        XCTAssertTrue(q.heard(m("IK1ABC F4XYZ R-05"), snr: 3, odd: true, auto: true))
        XCTAssertEqual(q.currentText, "F4XYZ IK1ABC RR73")
        XCTAssertFalse(q.sent())
    }

    func testAutoOffAndOthers() {
        var q = FTxQSO(myCall: "IK1ABC", myGrid: "JN45")
        q.answer(m("CQ DL2XYZ JO62"), snr: -12, odd: false)
        XCTAssertFalse(q.heard(m("IK1ABC DL2XYZ -08"), snr: -11, odd: false, auto: false))
        XCTAssertEqual(q.step, .tx1)
        // A message to me from someone else does not hijack the QSO.
        XCTAssertFalse(q.heard(m("IK1ABC OK1QQ -03"), snr: -11, odd: false, auto: true))
        XCTAssertEqual(q.dxCall, "DL2XYZ")
        // Double-click on a reply to me: the right answer at once.
        q.answer(m("IK1ABC OK1QQ R+02"), snr: -4, odd: true)
        XCTAssertEqual(q.currentText, "OK1QQ IK1ABC RR73")
        XCTAssertFalse(q.txOdd)
    }

    /// A non-standard own call: type 4 where the call must be readable,
    /// and the messages decode with the call in plain text.
    func testNonStandardCall() {
        XCTAssertTrue(FTxCodec.isStandard(call: "IK1ABC"))
        XCTAssertTrue(FTxCodec.isStandard(call: "IK1ABC/P"))
        XCTAssertFalse(FTxCodec.isStandard(call: "1KO125"))
        var q = FTxQSO(myCall: "1KO125", myGrid: "JN55")
        XCTAssertFalse(q.myCallIsStandard)
        q.callCQ(odd: false)
        XCTAssertEqual(q.currentText, "CQ 1KO125")
        q.answer(m("CQ DL2XYZ JO62"), snr: -12, odd: false)
        XCTAssertEqual(q.currentText, "<DL2XYZ> 1KO125")
        XCTAssertEqual(q.text(of: .tx2), "DL2XYZ 1KO125 -12")
        XCTAssertEqual(q.text(of: .tx4), "<DL2XYZ> 1KO125 RR73")

        // On the air: a receiver that never heard the call reads it.
        for (text, expected) in [("CQ 1KO125", "CQ 1KO125"), ("<DL2XYZ> 1KO125", "<DL2XYZ> 1KO125"),
                                 ("<DL2XYZ> 1KO125 RR73", "<DL2XYZ> 1KO125 RR73")] {
            var x = [Float](repeating: 0, count: 15 * 12_000)
            let a = FTxModulator.audio(for: text, protocol: .ft8, frequency: 1500, sampleRate: 12_000)!
            for (i, v) in a.enumerated() { x[6000 + i] = 0.3 * v }
            let d = FTxCodec.decode(x, sampleRate: 12_000, protocol: .ft8).map(\.text)
            XCTAssertEqual(d, [expected], text)
        }
    }

    func testGivesUp() {
        var q = FTxQSO(myCall: "IK1ABC", myGrid: "JN45")
        q.answer(m("CQ DL2XYZ JO62"), snr: -12, odd: false)
        for _ in 1..<FTxQSO.maxRepeats { XCTAssertTrue(q.sent()) }
        XCTAssertFalse(q.sent())
    }

    func testDXCCAndDistance() {
        let d = DXCC.shared
        XCTAssertGreaterThan(d.count, 300)
        XCTAssertEqual(d.lookup("IK1ABC")?.displayName, "Italy")
        XCTAssertEqual(d.lookup("IK1ABC")?.flag, "🇮🇹")
        XCTAssertEqual(d.lookup("DL2XYZ")?.displayName, "Germany")
        XCTAssertEqual(d.lookup("EA8/DL2XYZ")?.name, "Canary Islands")
        XCTAssertEqual(d.lookup("K1ABC/P")?.displayName, "USA")
        XCTAssertEqual(d.lookup("R6AR")?.displayName, "Russia")
        XCTAssertEqual(d.lookup("UA9SY")?.displayName, "Asiatic Russia")
        XCTAssertNil(d.lookup("IK1ABC/MM"))
        XCTAssertNil(d.lookup("<...>"))
        XCTAssertEqual(d.lookup("G4ABC")?.flag.unicodeScalars.first?.value, 0x1F3F4)
        // JN45 (N Italy) to JO62 (Berlin): about 800 km.
        let km = Maidenhead.distanceKm("JN45", "JO62")!
        XCTAssertEqual(Double(km), 800, accuracy: 80)
    }
}
