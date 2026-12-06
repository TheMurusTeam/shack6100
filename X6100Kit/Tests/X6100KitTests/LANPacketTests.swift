import XCTest
@testable import X6100Kit

final class LANPacketTests: XCTestCase {
    /// Expected values printed by passcode_encode() from the firmware's
    /// cat_lan_packets.h, compiled with gcc.
    func testPasscodeMatchesFirmware() {
        XCTAssertEqual(Passcode.encode("root"), [0x4d, 0x28, 0x53, 0x31])
        XCTAssertEqual(Passcode.encode("admin"), [0x38, 0x40, 0x6a, 0x24, 0x4d])
        XCTAssertEqual(Passcode.encode("X6100-mac~ZZ"),
                       [0x32, 0x65, 0x2d, 0x2d, 0x68, 0x59, 0x69, 0x33, 0x77, 0x4e, 0x50, 0x40])
    }

    func testSizesMatchFirmwareDispatch() {
        let auth = LANPacket.Auth(innerSeq: 0x30, tokenRequest: 0x1234, token: 7)
        XCTAssertEqual(LANPacket.control(type: 3, seq: 0, sentID: 1, receivedID: 0).count, 0x10)
        XCTAssertEqual(LANPacket.ping(seq: 1, sentID: 1, receivedID: 2, time: 3).count, 0x15)
        XCTAssertEqual(LANPacket.openClose(seq: 1, sentID: 1, receivedID: 2, civSeq: 0, open: true).count, 0x16)
        XCTAssertEqual(LANPacket.token(seq: 1, sentID: 1, receivedID: 2, auth: auth, requestType: 2).count, 0x40)
        XCTAssertEqual(LANPacket.login(seq: 1, sentID: 1, receivedID: 2, auth: auth,
                                       username: "root", password: "root", clientName: "t").count, 0x80)
        XCTAssertEqual(LANPacket.connInfo(seq: 1, sentID: 1, receivedID: 2, auth: auth, guid: [], radioName: "X6100",
                                          username: "root", rxAudio: false, sampleRate: 16000,
                                          civPort: 0, audioPort: 0).count, 0x90)
    }

    func testLoginLayout() {
        let auth = LANPacket.Auth(innerSeq: 0x30, tokenRequest: 0xBEEF, token: 0)
        let p = LANPacket.login(seq: 5, sentID: 0xAABBCCDD, receivedID: 0x11223344, auth: auth,
                                username: "root", password: "root", clientName: "Mac")
        let r = ByteReader(p)
        XCTAssertEqual(r.u32le(0x00), 0x80)
        XCTAssertEqual(r.u16le(0x04), 0)
        XCTAssertEqual(r.u16le(0x06), 5)
        XCTAssertEqual(r.u32le(0x08), 0xAABBCCDD)
        XCTAssertEqual(r.u32le(0x0C), 0x11223344)
        XCTAssertEqual(r.u32be(0x10), 0x70)        // payloadsize, big-endian
        XCTAssertEqual(r.u8(0x14), 0x01)
        XCTAssertEqual(r.u16be(0x16), 0x30)        // innerseq, big-endian
        XCTAssertEqual(r.u16le(0x1A), 0xBEEF)
        XCTAssertEqual(r.slice(0x40, 4), [0x4d, 0x28, 0x53, 0x31])
        XCTAssertEqual(r.slice(0x50, 4), [0x4d, 0x28, 0x53, 0x31])
        XCTAssertEqual(r.string(0x60, 16), "Mac")
    }

    func testCIVPacketRoundTrip() throws {
        let frame = CIVCommand.readFrequency().bytes
        let p = LANPacket.civ(seq: 9, sentID: 1, receivedID: 2, civSeq: 0x0102, frame: frame)
        XCTAssertEqual(p.count, 0x15 + frame.count)
        XCTAssertEqual(p[0x10], 0xC1)
        XCTAssertEqual(ByteReader(p).u16le(0x11), UInt16(frame.count))
        XCTAssertEqual(ByteReader(p).u16be(0x13), 0x0102)
        XCTAssertEqual(try XCTUnwrap(LANPacket.civPayload(p)), frame)
        // The open/close reply is 0x16 long too, but it is not CI-V.
        XCTAssertNil(LANPacket.civPayload(LANPacket.openClose(seq: 1, sentID: 1, receivedID: 2, civSeq: 0, open: true)))
    }

    func testHeaderRejectsWrongLength() {
        var p = LANPacket.control(type: 4, seq: 0, sentID: 1, receivedID: 2)
        XCTAssertNotNil(LANPacket.header(p))
        p.append(0)
        XCTAssertNil(LANPacket.header(p))
    }
}
