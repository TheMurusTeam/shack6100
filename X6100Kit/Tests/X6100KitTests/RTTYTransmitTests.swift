import XCTest
@testable import X6100Kit

final class RTTYTransmitTests: XCTestCase {
    private func decode(_ samples: [Int16], settings: RTTYSettings) -> String {
        final class Box: @unchecked Sendable { var text = "" }
        let box = Box()
        let d = RTTYDecoder(settings: settings, mode: .usbData, onText: { box.text += $0 })
        var i = 0
        while i < samples.count {
            d.process(Array(samples[i..<min(i + 592, samples.count)]))
            i += 592
        }
        return box.text
    }

    func testTransmissionDecodesAsItsEcho() {
        let s = RTTYSettings()
        let tx = RTTYTransmission(text: "cq cq de iu2abc 599\nk", settings: s, mode: .usbData)
        XCTAssertEqual(tx.text, "\nCQ CQ DE IU2ABC 599\nK\n")
        XCTAssertTrue(decode(tx.samples, settings: s).contains("CQ CQ DE IU2ABC 599\nK"))
    }

    func testDWDWithoutUSOS() {
        var s = RTTYSettings()
        s.baud = 50; s.shift = 450; s.reverse = true; s.unshiftOnSpace = false
        let tx = RTTYTransmission(text: "FR 27. 12Z 3-4", settings: s, mode: .usbData)
        XCTAssertTrue(decode(tx.samples, settings: s).contains("FR 27. 12Z 3-4"))
    }

    func testEchoTimesAndDuration() {
        let s = RTTYSettings()   // 45.45 bd: 165 ms per character
        let tx = RTTYTransmission(text: "\nAB\n", settings: s, mode: .usbData)
        // Codes: LTRS, CR, LF, A, B, CR, LF
        let per = 7.5 / 45.45
        XCTAssertEqual(tx.echo.map(\.character), ["\n", "A", "B", "\n"])
        XCTAssertEqual(tx.echo[0].time, RTTYTransmission.lead + 3 * per, accuracy: 1e-9)
        XCTAssertEqual(tx.echo[1].time, RTTYTransmission.lead + 4 * per, accuracy: 1e-9)
        XCTAssertEqual(tx.echo[3].time, RTTYTransmission.lead + 7 * per, accuracy: 1e-9)
        XCTAssertEqual(tx.duration, RTTYTransmission.lead + 7 * per + RTTYTransmission.tail, accuracy: 0.001)
    }

    func testUnsupportedCharactersAreLeftOut() {
        let tx = RTTYTransmission(text: "città @ 73", settings: RTTYSettings(), mode: .usbData)
        XCTAssertEqual(tx.text, "\nCITT  73\n")
    }

    func testAmplitude() {
        let tx = RTTYTransmission(text: "RY", settings: RTTYSettings(), mode: .usbData, amplitude: 5000)
        XCTAssertEqual(Int(tx.samples.map { abs(Int($0)) }.max() ?? 0), 5000, accuracy: 2)
    }
}

final class KeyboardMacroTests: XCTestCase {
    let station = StationInfo(callsign: "IK1ABC", locator: "JN45", qth: "", name: "Mario")

    func testExpand() {
        let out = KeyboardMacro.expand("<CALL> DE <MYCALL> NAME <MYNAME> LOC <MYLOC> QTH <MYQTH>",
                                       station: station, dxCall: " dl1xyz ")
        XCTAssertEqual(out, "DL1XYZ DE IK1ABC NAME Mario LOC JN45 QTH <MYQTH>")
        XCTAssertEqual(KeyboardMacro.placeholders(in: out), ["<MYQTH>"])
    }

    func testEmptyDXStays() {
        let out = KeyboardMacro.expand("<CALL> DE <MYCALL>", station: station, dxCall: "")
        XCTAssertEqual(out, "<CALL> DE IK1ABC")
        XCTAssertEqual(KeyboardMacro.placeholders(in: out), ["<CALL>"])
    }

    func testNoStation() {
        let out = KeyboardMacro.expand("DE <MYCALL>", station: nil, dxCall: "")
        XCTAssertEqual(KeyboardMacro.placeholders(in: out), ["<MYCALL>"])
    }

    func testPlaceholdersIgnoreOtherBrackets() {
        XCTAssertEqual(KeyboardMacro.placeholders(in: "a < b > c <x> <CALL"), [])
    }

    func testCallsigns() {
        for c in ["IK1ABC", "dl1xyz", "IU2ABC/P", "9A1A", "K1ABC/MM"] {
            XCTAssertTrue(KeyboardMacro.looksLikeCallsign(c), c)
        }
        for c in ["CQ", "599", "DE", "RYRYRY", "/P", "ABC/", "IK1ABC!"] {
            XCTAssertFalse(KeyboardMacro.looksLikeCallsign(c), c)
        }
    }

    func testDefaultsHavePlaceholdersOnly() {
        for m in KeyboardMacro.rttyDefaults {
            let p = KeyboardMacro.placeholders(in: m.text)
            XCTAssertTrue(Set(p).isSubset(of: ["<CALL>", "<MYCALL>", "<MYLOC>", "<MYQTH>", "<MYNAME>"]), m.name)
        }
    }
}
