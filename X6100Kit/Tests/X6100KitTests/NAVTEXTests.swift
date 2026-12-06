import Synchronization
import XCTest
@testable import X6100Kit

/// navtex_ma42.wav: a NAVTEX bulletin (ZCZC MA42 … NNNN, a position in it)
/// sent in SITOR-B by the firmware's tests/navtex/sitorb_gen at 16 kHz,
/// 6 dB SNR in 2500 Hz, tones around 1000 Hz.
final class NAVTEXTests: XCTestCase {
    private func recording() throws -> [Int16] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "navtex_ma42", withExtension: "wav"))
        let data = try Data(contentsOf: url)
        return data.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    private func decode(_ samples: [Int16]) -> [NAVTEXEvent] {
        let events = Mutex<[NAVTEXEvent]>([])
        let rx = NAVTEXReceiver { e in events.withLock { $0.append(e) } }
        var i = 0
        while i < samples.count {
            rx.process(Array(samples[i ..< min(i + 320, samples.count)]))
            i += 320
        }
        for _ in 0 ..< 200 { rx.process([Int16](repeating: 0, count: 320)) }
        return events.withLock { $0 }
    }

    func testBulletin() throws {
        let events = decode(try recording())
        let text = String(decoding: events.compactMap { e -> UInt8? in
            if case .character(let c, _) = e { return c } else { return nil } }, as: UTF8.self)
        XCTAssertTrue(text.contains("NAPOLI RADIO"), text)
        XCTAssertTrue(events.contains { if case .sync(true) = $0 { return true } else { return false } })

        let asm = NAVTEXAssembler()
        var got: [NAVTEXBulletin] = []
        asm.onBulletin = { got.append($0) }
        let t0 = Date(timeIntervalSince1970: 1_795_000_000)
        for (i, e) in events.enumerated() { asm.feed(e, now: t0.addingTimeInterval(Double(i) * 0.14)) }
        asm.flush()
        let b = try XCTUnwrap(got.first)
        XCTAssertEqual(b.code, "MA42")
        XCTAssertEqual(b.subject, "Navigational warning")
        XCTAssertFalse(b.lostHead)
        XCTAssertFalse(b.lostTail)
        XCTAssertGreaterThan(b.quality, 90)
        XCTAssertEqual(b.summary.station, "NAPOLI RADIO")
        let m = b.marked
        XCTAssertTrue(m.marks.contains(.position), "the position 40-50.2N 014-15.3E")

        // Saved as the radio saves it, and received again: merged.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("navtex-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = NAVTEXStore(folder: dir)
        store.add(b)
        let again = store.add(b)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(again.receptions, 2)
        XCTAssertEqual(NAVTEXStore(folder: dir).items.first?.code, "MA42")
        let loaded = try XCTUnwrap(store.bulletin(again))
        XCTAssertEqual(loaded.text, b.text)
    }

    func testTones() throws {
        let samples = try recording()
        let rx = NAVTEXReceiver { _ in }
        // 5 s in: phasing or text.
        rx.process(Array(samples[0 ..< 80_000]))
        rx.startToneMeasure()
        rx.process(Array(samples[80_000 ..< 88_000]))
        let t = try XCTUnwrap(rx.endToneMeasure())
        XCTAssertTrue(t.looksLikeSITORB, "tone \(t.tone) one \(t.one) low \(t.lowHz)")
        // Silence-ish noise: no.
        rx.startToneMeasure()
        var noise = [Int16](repeating: 0, count: 8000)
        var seed: UInt32 = 1
        for i in noise.indices { seed = seed &* 1_103_515_245 &+ 12345; noise[i] = Int16(truncatingIfNeeded: Int(seed >> 16) % 2000 - 1000) }
        rx.process(noise)
        XCTAssertFalse(try XCTUnwrap(rx.endToneMeasure()).looksLikeSITORB)
    }

    func testScanOrder() {
        let s = NAVTEXFrequencies.scanOrder
        XCTAssertEqual(s.first, 490_000)
        XCTAssertEqual(s, s.sorted())
        XCTAssertEqual(Set(s).count, s.count)
        var tuned: [Int] = []
        let scan = NAVTEXScan(frequencies: [490_000, 518_000])
        scan.tune = { tuned.append($0) }
        scan.endMeasure = { nil }
        scan.start(now: 0)
        var now = 0.0
        while tuned.count < 3 { now += 0.05; scan.tick(now: now, dial: NAVTEX.dialHz(channel: tuned.last!)) }
        XCTAssertEqual(tuned, [490_000, 518_000, 490_000])
        scan.tick(now: now + 0.05, dial: 1)
        XCTAssertFalse(scan.isRunning)
    }
}
