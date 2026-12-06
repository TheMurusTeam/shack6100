import Foundation
import Synchronization
import XCTest
@testable import X6100Kit

final class DSCTests: XCTestCase {
    /// A safety individual call, ship 247123450 to coast station 002470110,
    /// made by the firmware's dsc_gen (SNR 6 dB, 12 kHz).
    func testDecodesCall() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "dsc_call", withExtension: "wav"))
        let data = try Data(contentsOf: url)
        let pcm: [Int16] = data.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        let calls = Mutex<[DSCCall]>([])
        let rx = DSCReceiver(sampleRate: 12_000) { c in calls.withLock { $0.append(c) } }
        rx.channelHz = 8_414_500
        var i = 0
        while i < pcm.count {
            rx.process(Array(pcm[i..<min(i + 240, pcm.count)]), time: 1_800_000_000)
            i += 240
        }
        rx.process([Int16](repeating: 0, count: 24_000), time: 1_800_000_000)
        rx.flush()
        let got = calls.withLock { $0 }
        XCTAssertEqual(got.count, 1)
        let c = try XCTUnwrap(got.first)
        XCTAssertEqual(c.id, 1)
        XCTAssertTrue(c.isVerified)
        XCTAssertEqual(c.category, .safety)       // 108
        XCTAssertEqual(c.fromID, "247123450")
        XCTAssertEqual(c.toID, "002470110")
        XCTAssertEqual(c.fromKind, .ship)
        XCTAssertEqual(c.toKind, .coast)
        XCTAssertEqual(c.channelHz, 8_414_500)
        XCTAssertEqual(c.endOfSequence, 117)
        XCTAssertFalse(c.summary.isEmpty)
        XCTAssertFalse(c.fields.isEmpty)
        XCTAssertGreaterThan(c.quality, 80)
        XCTAssertFalse(c.explanation(fromName: "TEST SHIP", toName: nil, distressName: nil).isEmpty)
        XCTAssertEqual(DSCStations.flag(of: "247123450"), "🇮🇹")
        XCTAssertEqual(DSCStations.iso(of: "002470110"), "it")
        XCTAssertNil(DSCStations.iso(of: "000000000"))
    }

    func testShipsDatabase() throws {
        let path = "/tmp/dsc_ships.bin"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no database here")
        XCTAssertGreaterThan(DSCStations.openDatabase(path: path), 100_000)
        XCTAssertNil(DSCStations.lookup("123"))
        XCTAssertEqual(DSCStations.lookup("205513530")?.name, "EVY")
    }

    func testChannels() {
        XCTAssertEqual(DSCChannels.groups.first?.channels.count, 6)
        XCTAssertEqual(DSCChannels.dialHz(channel: 8_414_500), 8_413_500)
    }
}
