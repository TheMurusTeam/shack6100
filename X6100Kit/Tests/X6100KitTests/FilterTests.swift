import XCTest
@testable import X6100Kit

final class FilterTests: XCTestCase {
    private func frame(_ bytes: [UInt8]) -> CIVFrame {
        var parser = CIVStreamParser()
        return parser.feed(bytes)[0]
    }

    func testReadEdgesCommand() {
        XCTAssertEqual(CIVCommand.readFilterEdges().bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x7E, 0x01, 0xFD])
    }

    func testSetEdgesCommand() {
        XCTAssertEqual(CIVCommand.setFilterEdges(low: 50, high: 2950).bytes,
                       [0xFE, 0xFE, 0xA4, 0xE0, 0x7E, 0x01, 0x00, 0x50, 0x29, 0x50, 0xFD])
        XCTAssertEqual(CIVCommand.setFilterEdges(low: 400, high: 6000).bytes,
                       [0xFE, 0xFE, 0xA4, 0xE0, 0x7E, 0x01, 0x04, 0x00, 0x60, 0x00, 0xFD])
    }

    func testDecodeEdges() {
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x01, 0x01, 0x00, 0x25, 0x00, 0xFD])
        XCTAssertEqual(CIVEvent(frame: f), .filterEdges(low: 100, high: 2500))
    }

    func testDecodeEdgesRejectsBadBCD() {
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x01, 0x0A, 0x00, 0x25, 0x00, 0xFD])
        if case .filterEdges = CIVEvent(frame: f) { XCTFail("bad BCD accepted") }
    }

    func testDecodeCWPitch() {
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x14, 0x09, 0x01, 0x28, 0xFD])   // 128
        XCTAssertEqual(CIVEvent(frame: f), .cwPitch(600))
        XCTAssertEqual(CWPitch.hertz(civValue: 0), 300)
        XCTAssertEqual(CWPitch.hertz(civValue: 255), 900)
    }

    func testEstimate() {
        XCTAssertEqual(FilterEdges.estimate(mode: .usb, width: 2900, cwPitch: nil),
                       FilterEdges(low: 50, high: 2950, isExact: false))
        XCTAssertEqual(FilterEdges.estimate(mode: .am, width: 4000, cwPitch: nil),
                       FilterEdges(low: 0, high: 4000, isExact: false))
        XCTAssertEqual(FilterEdges.estimate(mode: .cw, width: 500, cwPitch: 700),
                       FilterEdges(low: 450, high: 950, isExact: false))
        XCTAssertEqual(FilterEdges.estimate(mode: .cw, width: 2000, cwPitch: 600),
                       FilterEdges(low: 0, high: 2000, isExact: false))
        XCTAssertNil(FilterEdges.estimate(mode: nil, width: 2900, cwPitch: nil))
    }

    func testRadioRange() {
        let e = FilterEdges(low: 100, high: 2500)
        XCTAssertEqual(e.radioRange(dial: 14_200_000, mode: .usb), 14_200_100...14_202_500)
        XCTAssertEqual(e.radioRange(dial: 7_100_000, mode: .lsb), 7_097_500...7_099_900)
        // CW: around the dial (the radio's lo offset of the pitch).
        let cw = FilterEdges(low: 450, high: 950)
        XCTAssertEqual(cw.radioRange(dial: 7_000_000, mode: .cw), 6_999_750...7_000_250)
        XCTAssertEqual(cw.radioRange(dial: 7_000_000, mode: .cw, pitch: 700), 6_999_750...7_000_250)
        XCTAssertEqual(cw.radioRange(dial: 7_000_000, mode: .cwr, pitch: 700), 6_999_750...7_000_250)
        XCTAssertEqual(FilterEdges(low: 500, high: 900).radioRange(dial: 7_000_000, mode: .cw, pitch: 600),
                       6_999_900...7_000_300)
        XCTAssertEqual(FilterEdges(low: 0, high: 4000).radioRange(dial: 6_000_000, mode: .am),
                       5_996_000...6_004_000)
    }
}

final class FilterEditingTests: XCTestCase {
    func testGroups() {
        XCTAssertEqual(FilterGroup(.lsb), .ssb)
        XCTAssertEqual(FilterGroup(.usbData), .data)
        XCTAssertEqual(FilterGroup(.cwr), .cw)
        XCTAssertEqual(FilterGroup(.nfm), .am)
        XCTAssertTrue(FilterGroup.ssb.hasTwoEdges)
        XCTAssertFalse(FilterGroup.cw.hasTwoEdges)
    }

    func testPresetTitles() {
        XCTAssertEqual(FilterGroup.ssb.presets.map(\.title), ["1.8k", "2.4k", "3.0k"])
        XCTAssertEqual(FilterGroup.data.presets.map(\.title), ["500", "2.4k", "3.0k"])
        XCTAssertEqual(FilterGroup.cw.presets.map(\.title), ["250", "500", "1.2k"])
        XCTAssertEqual(FilterGroup.am.presets.map(\.title), ["3.0k", "4.0k", "5.0k"])
    }

    func testCWWidthCentredOnPitch() {
        XCTAssertEqual(FilterGroup.cw.edges(width: 500, cwPitch: 600), FilterEdges(low: 350, high: 850))
        XCTAssertEqual(FilterGroup.cw.edges(width: 1200, cwPitch: 600), FilterEdges(low: 0, high: 1200))
        // Pitch too low to centre: starts at 0 with the full width, as the firmware does.
        XCTAssertEqual(FilterGroup.cw.edges(width: 1200, cwPitch: 500), FilterEdges(low: 0, high: 1200))
        XCTAssertEqual(FilterGroup.am.edges(width: 4000, cwPitch: nil), FilterEdges(low: 0, high: 4000))
        XCTAssertEqual(FilterGroup.am.edges(width: 9000, cwPitch: nil), FilterEdges(low: 0, high: 6000))
    }

    func testPresetMatching() {
        let p = FilterGroup.ssb.presets[1]
        XCTAssertTrue(p.matches(FilterEdges(low: 300, high: 2700), in: .ssb))
        XCTAssertFalse(p.matches(FilterEdges(low: 200, high: 2600), in: .ssb))
        XCTAssertTrue(FilterGroup.cw.presets[1].matches(FilterEdges(low: 450, high: 950), in: .cw))
    }

    func testClamp() {
        XCTAssertEqual(FilterGroup.ssb.clamp(low: 3000, high: 2900), FilterEdges(low: 2800, high: 2900))
        XCTAssertEqual(FilterGroup.ssb.clamp(low: 3000, high: 2900, keepingLow: true), FilterEdges(low: 3000, high: 3100))
        XCTAssertEqual(FilterGroup.ssb.clamp(low: -50, high: 7000), FilterEdges(low: 0, high: 6000))
    }
}

final class NotchTests: XCTestCase {
    private func frame(_ bytes: [UInt8]) -> CIVFrame {
        var parser = CIVStreamParser()
        return parser.feed(bytes)[0]
    }

    func testNotchCommands() {
        XCTAssertEqual(CIVCommand.readNotch().bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x7E, 0x02, 0xFD])
        XCTAssertEqual(CIVCommand.setNotch(NotchState(isOn: true, isAuto: false, center: 1500, width: 30)).bytes,
                       [0xFE, 0xFE, 0xA4, 0xE0, 0x7E, 0x02, 0x01, 0x00, 0x15, 0x00, 0x00, 0x30, 0xFD])
    }

    func testDecodeNotch() {
        let f = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x02, 0x00, 0x01, 0x10, 0x00, 0x00, 0x50, 0xFD])
        XCTAssertEqual(CIVEvent(frame: f), .notch(NotchState(isOn: false, isAuto: true, center: 1000, width: 50)))
        let bad = frame([0xFE, 0xFE, 0xE0, 0xA4, 0x7E, 0x02, 0x02, 0x00, 0x10, 0x00, 0x00, 0x50, 0xFD])
        if case .notch = CIVEvent(frame: bad) { XCTFail("ON = 02 accepted") }
    }

    func testAttenuator() {
        XCTAssertEqual(CIVCommand.readAttenuator().bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x11, 0xFD])
        XCTAssertEqual(CIVCommand.setAttenuator(true).bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x11, 0x20, 0xFD])
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x11, 0x20, 0xFD])), .attenuator(true))
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x11, 0x00, 0xFD])), .attenuator(false))
    }

    func testAGC() {
        XCTAssertEqual(CIVCommand.readAGC().bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x16, 0x12, 0xFD])
        XCTAssertEqual(CIVCommand.setAGC(.slow).bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x16, 0x12, 0x03, 0xFD])
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x16, 0x12, 0x02, 0xFD])), .agc(.auto))
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x16, 0x12, 0x00, 0xFD])), .agc(.off))
        if case .agc = CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x16, 0x12, 0x04, 0xFD])) { XCTFail("04 accepted") }
        // NB is still a function.
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x16, 0x22, 0x01, 0xFD])), .function(.noiseBlanker, true))
        XCTAssertEqual(AGCMode(name: "Fast"), .fast)
        XCTAssertEqual(AGCMode.off.next, .slow)
    }

    func testSnapAndVisibility() {
        XCTAssertEqual(NotchState.snapCenter(1234), 1250)
        XCTAssertEqual(NotchState.snapCenter(20), 100)
        XCTAssertEqual(NotchState.snapCenter(9000), 3000)
        XCTAssertEqual(NotchState.snapWidth(33), 35)
        XCTAssertEqual(NotchState.snapWidth(2), 10)
        let n = NotchState(isOn: true, isAuto: false, center: 1000, width: 50)
        XCTAssertTrue(n.isShown(in: .usb))
        XCTAssertFalse(n.isShown(in: .am))
        XCTAssertFalse(NotchState(isOn: true, isAuto: true, center: 1000, width: 50).isShown(in: .usb))
        XCTAssertEqual(n.audioRange, 950...1050)
    }
}

final class ScopeZoomTests: XCTestCase {
    func testCommand() {
        // zoom 4 -> half span 12500 Hz, 10 BCD digits LE: 00 25 01 00 00
        XCTAssertEqual(CIVCommand.setScopeZoom(4).bytes,
                       [0xFE, 0xFE, 0xA4, 0xE0, 0x27, 0x15, 0x00, 0x00, 0x25, 0x01, 0x00, 0x00, 0xFD])
        XCTAssertEqual(CIVCommand.setScopeZoom(1).bytes,
                       [0xFE, 0xFE, 0xA4, 0xE0, 0x27, 0x15, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0xFD])
    }

    func testValidateAndFrames() {
        XCTAssertEqual(ScopeZoom.validate(3), 2)
        XCTAssertEqual(ScopeZoom.validate(16), 8)
        XCTAssertEqual(ScopeZoom.validate(0), 1)
        let f = ScopeFrame(mode: .center, lowerEdge: 14_193_750, upperEdge: 14_206_250, outOfRange: false, values: [0, 0])
        XCTAssertEqual(ScopeZoom.zoom(of: f), 8)
    }
}

final class TransmitTests: XCTestCase {
    private func frame(_ bytes: [UInt8]) -> CIVFrame {
        var parser = CIVStreamParser()
        return parser.feed(bytes)[0]
    }

    func testPTTCommands() {
        XCTAssertEqual(CIVCommand.setTransmit(true).bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x1C, 0x00, 0x01, 0xFD])
        XCTAssertEqual(CIVCommand.setTransmit(false).bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x1C, 0x00, 0x00, 0xFD])
        XCTAssertEqual(CIVCommand.readTransmit().bytes, [0xFE, 0xFE, 0xA4, 0xE0, 0x1C, 0x00, 0xFD])
    }

    func testPTTState() {
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x1C, 0x00, 0x01, 0xFD])), .transmitting(true))
        XCTAssertEqual(CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x1C, 0x00, 0x00, 0xFD])), .transmitting(false))
        // The answer to a set (1C 00 FB) is not a state.
        if case .transmitting = CIVEvent(frame: frame([0xFE, 0xFE, 0xE0, 0xA4, 0x1C, 0x00, 0xFB, 0xFD])) {
            XCTFail("ack taken as TX state")
        }
    }

    func testAudioPacketRoundTrip() {
        let samples: [Int16] = [0, 1, -1, 32767, -32768]
        let b = LANPacket.audio(sentID: 0x11223344, receivedID: 0x55667788, sendSeq: 0x0102, samples: samples)
        XCTAssertEqual(b.count, 0x18 + 10)
        XCTAssertEqual(Array(b[0..<4]), [UInt8(b.count), 0, 0, 0])          // length LE
        XCTAssertEqual(Array(b[0x10..<0x12]), [0x80, 0x00])                // ident 0x0080
        XCTAssertEqual(Array(b[0x16..<0x18]), [0x00, 0x0A])                // datalen BE
        let parsed = LANPacket.audioPayload(b)
        XCTAssertEqual(parsed?.sequence, 0x0102)
        XCTAssertEqual(parsed?.samples, samples)
    }
}
