import XCTest
@testable import X6100Kit

final class PSKReporterTests: XCTestCase {
    func testTopic() {
        XCTAssertEqual(PSKReporter.senderTopic("i/su2ei"), "pskr/filter/v2/+/+/I.SU2EI/#")
        XCTAssertEqual(PSKReporter.senderTopic("F/M0LTE/P"), "pskr/filter/v2/+/+/F.M0LTE.P/#")
        let id = PSKReporter.clientID(call: "I/SU2EI")
        XCTAssertTrue(id.hasPrefix("x6100-mac-I-SU2EI-"))
        XCTAssertFalse(id.contains("+") || id.contains("#"))
    }

    func testSpot() {
        let json = #"{"sq":123456789,"f":14074512,"b":"20m","md":"FT8","rp":-12,"t":1700000000,"t_tx":1700000000,"sc":"I/SU2EI","sl":"JN45","sa":248,"rc":"G7EVY","rl":"IO91wm","ra":223}"#
        let s = PSKSpot.parse(Data(json.utf8))
        XCTAssertEqual(s?.sequence, 123456789)
        XCTAssertEqual(s?.band, "20m")
        XCTAssertEqual(s?.mode, "FT8")
        XCTAssertEqual(s?.report, -12)
        XCTAssertEqual(s?.senderCall, "I/SU2EI")
        XCTAssertEqual(s?.receiverLocator, "IO91wm")
        XCTAssertNil(PSKSpot.parse(Data("{}".utf8)))
    }

    func testConnectAndSubscribe() {
        let c = [UInt8](MQTT.connect(clientID: "ab", keepAlive: 60))
        XCTAssertEqual(c, [0x10, 14, 0, 4, 77, 81, 84, 84, 4, 2, 0, 60, 0, 2, 97, 98])
        let s = [UInt8](MQTT.subscribe(packetID: 1, topics: ["a/b"]))
        XCTAssertEqual(s, [0x82, 8, 0, 1, 0, 3, 97, 47, 98, 0])
        // Remaining length over 127: two bytes.
        let long = [UInt8](MQTT.packet(0x30, Data(count: 200)))
        XCTAssertEqual(Array(long.prefix(3)), [0x30, 0xC8, 0x01])
    }

    func testReaderSplitsAndJoins() {
        var r = MQTT.Reader()
        var publish = Data([0x30])
        var body = Data()
        body.append(string: "pskr/x")
        body.append(Data("{\"sq\":1}".utf8))
        publish.append(UInt8(body.count))
        publish.append(body)
        let all = Data([0x20, 2, 0, 0]) + Data([0x90, 3, 0, 1, 0]) + publish + Data([0xD0, 0])
        // Byte by byte: nothing is lost across reads.
        var got: [MQTT.Packet] = []
        for b in all { got += r.feed(Data([b])) }
        XCTAssertEqual(got, [.connAck(returnCode: 0), .subAck(packetID: 1),
                             .publish(topic: "pskr/x", payload: Data("{\"sq\":1}".utf8)), .pingResp])
        // All at once.
        var r2 = MQTT.Reader()
        XCTAssertEqual(r2.feed(all), got)
    }
}
