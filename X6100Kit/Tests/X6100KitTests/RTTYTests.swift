import XCTest
@testable import X6100Kit

final class RTTYTests: XCTestCase {
    private func decode(_ samples: [Int16], settings: RTTYSettings, mode: OperatingMode = .usbData) -> String {
        final class Box: @unchecked Sendable { var text = "" }
        let box = Box()
        let d = RTTYDecoder(settings: settings, mode: mode, onText: { box.text += $0 })
        // In packets, like the radio's stream.
        var i = 0
        while i < samples.count {
            d.process(Array(samples[i..<min(i + 592, samples.count)]))
            i += 592
        }
        return box.text
    }

    func testHam() {
        let s = RTTYSettings()
        let text = "RYRY CQ CQ DE IU2ABC 599 TU"
        XCTAssertTrue(decode(RTTYEncoder.samples(text, settings: s), settings: s).contains(text))
    }

    func testDWDWithNoise() {
        let s = RTTYSettings(shift: 450, baud: 50)
        let text = "WEATHER 1012 HPA"
        var g = SystemRandomNumberGenerator()
        let noisy = RTTYEncoder.samples(text, settings: s).map { v -> Int16 in
            Int16(clamping: Int(v) + Int.random(in: -4000...4000, using: &g))
        }
        XCTAssertTrue(decode(noisy, settings: s).contains(text))
    }

    func testReverseAndSideband() {
        let s = RTTYSettings()
        let lsb = RTTYEncoder.samples("LSB TEST", settings: s, mode: .lsbData)
        XCTAssertTrue(decode(lsb, settings: s, mode: .lsbData).contains("LSB TEST"))
        // Same audio decoded with the wrong polarity gives nothing sensible.
        XCTAssertFalse(decode(lsb, settings: s, mode: .usbData).contains("LSB TEST"))
        var r = s
        r.reverse = true
        XCTAssertTrue(decode(lsb, settings: r, mode: .usbData).contains("LSB TEST"))
    }

    /// A station that does not send FIGS again after a space (DWD): only
    /// with unshift-on-space off do the figures stay figures.
    func testUnshiftOnSpace() {
        var s = RTTYSettings(shift: 450, baud: 50)
        let audio = RTTYEncoder.samples("FR 27. 12Z 3-4", settings: s, unshiftOnSpace: false)
        s.unshiftOnSpace = false
        XCTAssertTrue(decode(audio, settings: s).contains("FR 27. 12Z 3-4"))
        s.unshiftOnSpace = true
        XCTAssertFalse(decode(audio, settings: s).contains("12Z"))
        XCTAssertTrue(RTTYPreset.all[2].matches(RTTYSettings(shift: 450, baud: 50, reverse: true, unshiftOnSpace: false)))
    }

    func testFilter() {
        XCTAssertEqual(RTTYSettings().filterEdges, FilterEdges(low: 590, high: 1010))
        XCTAssertEqual(RTTYSettings(shift: 450, baud: 50).filterEdges, FilterEdges(low: 450, high: 1150))
    }
}
