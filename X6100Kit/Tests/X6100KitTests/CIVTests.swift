import XCTest
@testable import X6100Kit

final class CIVTests: XCTestCase {
    func testBCDFrequencyRoundTrip() {
        // 14.074.000 Hz -> 00 40 07 14 00 (least significant byte first)
        XCTAssertEqual(BCD.encodeLE(14_074_000), [0x00, 0x40, 0x07, 0x14, 0x00])
        XCTAssertEqual(BCD.decodeLE([0x00, 0x40, 0x07, 0x14, 0x00]), 14_074_000)
        XCTAssertEqual(BCD.decodeLE(BCD.encodeLE(7_123_456)), 7_123_456)
        XCTAssertNil(BCD.decodeLE([0x0A]))
        XCTAssertEqual(BCD.decodeByte(0x11), 11)
    }

    func testSetFrequencyFrame() {
        XCTAssertEqual(CIVCommand.setFrequency(7_074_000).bytes,
                       [0xFE, 0xFE, 0xA4, 0xE0, 0x05, 0x00, 0x40, 0x07, 0x07, 0x00, 0xFD])
    }

    func testStreamParserSplitsAndResyncs() {
        var p = CIVStreamParser()
        let a = CIVCommand.readFrequency().bytes
        let b = CIVFrame(to: 0xE0, from: 0xA4, command: 0x03, payload: BCD.encodeLE(3_573_000)).bytes
        // Garbage, an extra preamble byte, and a frame split across feeds.
        var frames = p.feed([0x12, 0x34] + [0xFE] + a + b.prefix(4))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].command, 0x03)
        frames = p.feed(b.dropFirst(4))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(CIVEvent(frame: frames[0]), .frequency(3_573_000))
    }

    func testEvents() {
        XCTAssertEqual(CIVEvent(frame: CIVFrame(to: 0, from: 0xA4, command: 0x01, payload: [0x01])), .mode(civMode: 1))
        XCTAssertEqual(CIVEvent(frame: CIVFrame(to: 0xE0, from: 0xA4, command: 0x1A, payload: [0x06, 0x01, 0x01])), .dataMode(true))
        XCTAssertEqual(CIVEvent(frame: CIVFrame(to: 0xE0, from: 0xA4, command: 0xFB)), .ok)
    }

    /// Every command the app sends must be at least 7 bytes long: the
    /// firmware's LAN server drops shorter CI-V frames.
    func testCommandsSurviveFirmwareLANLengthCheck() {
        let sent = [CIVCommand.readSelectedFrequency(), CIVCommand.readSelectedMode(), CIVCommand.readDataMode(),
                    CIVCommand.setFrequency(7_074_000), CIVCommand.setMode(.usb), CIVCommand.setDataMode(true),
                    CIVCommand.setScope(true), CIVCommand.setScopeDataOutput(true)]
        for f in sent { XCTAssertGreaterThanOrEqual(f.bytes.count, 7, "\(f)") }
    }

    func testSelectedVFOReplies() {
        let freq = CIVFrame(to: 0xE0, from: 0xA4, command: 0x25, payload: [0x00] + BCD.encodeLE(14_074_000))
        XCTAssertEqual(CIVEvent(frame: freq), .frequency(14_074_000))
        let mode = CIVFrame(to: 0xE0, from: 0xA4, command: 0x26, payload: [0x00, 0x01, 0x01, 0x01])
        XCTAssertEqual(CIVEvent(frame: mode), .modeAndData(civMode: 0x01, data: true))
    }

    func testModes() {
        XCTAssertEqual(OperatingMode(civMode: 0x01, data: true), .usbData)
        XCTAssertEqual(OperatingMode(civMode: 0x03, data: true), .cw)
        XCTAssertNil(OperatingMode(civMode: 0x04, data: false))
        XCTAssertEqual(CIVCommand.setDataMode(true).payload, [0x06, 0x01, 0x01])
    }

    /// A frame exactly as scope_streamer_push_data() builds it.
    static func firmwareScopeFrame(center: Int, halfSpan: Int, values: [UInt8]) -> [UInt8] {
        var b: [UInt8] = [0xFE, 0xFE, 0x00, 0xA4, 0x27, 0x00, 0x00, 0x01, 0x01, 0x00]
        b += BCD.encodeLE(center) + BCD.encodeLE(halfSpan) + [0x00] + values + [0xFD]
        return b
    }

    func testScopeCenterMode() throws {
        let values = (0..<475).map { UInt8($0 % 201) }
        let bytes = Self.firmwareScopeFrame(center: 14_074_000, halfSpan: 50_000, values: values)
        var p = CIVStreamParser()
        let frame = try XCTUnwrap(p.feed(bytes).first)
        guard case .scope(let payload) = CIVEvent(frame: frame) else { return XCTFail("not scope") }
        var a = ScopeAssembler()
        let s = try XCTUnwrap(a.process(payload))
        XCTAssertEqual(s.mode, .center)
        XCTAssertEqual(s.lowerEdge, 14_024_000)
        XCTAssertEqual(s.upperEdge, 14_124_000)
        XCTAssertEqual(s.values, values)
        XCTAssertFalse(s.outOfRange)
    }

    func testScopeMultiDivision() throws {
        // USB style: division 01 carries only the header (fixed mode edges).
        var a = ScopeAssembler()
        let header: [UInt8] = [0x00, 0x00, 0x01, 0x03, 0x01] + BCD.encodeLE(7_000_000) + BCD.encodeLE(7_200_000) + [0x00]
        XCTAssertNil(a.process(header))
        XCTAssertNil(a.process([0x00, 0x00, 0x02, 0x03, 10, 20]))
        let s = try XCTUnwrap(a.process([0x00, 0x00, 0x03, 0x03, 30, 250]))
        XCTAssertEqual(s.lowerEdge, 7_000_000)
        XCTAssertEqual(s.upperEdge, 7_200_000)
        XCTAssertEqual(s.values, [10, 20, 30, 200])   // clamped to 200

        // A missing division drops the sweep.
        XCTAssertNil(a.process(header))
        XCTAssertNil(a.process([0x00, 0x00, 0x03, 0x03, 1]))
    }
}
