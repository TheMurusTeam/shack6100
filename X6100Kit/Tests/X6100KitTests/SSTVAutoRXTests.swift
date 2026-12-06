import Synchronization
import XCTest
@testable import X6100Kit

/// Auto RX cases found on 2026-11-29: the live rows of the two-row modes
/// (one line drawn as two rows: Robot 24, PD, Martin M3/M4, Scottie S3/S4),
/// and pictures sent one after the other.
final class SSTVAutoRXTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        let events = Mutex<[SSTVEvent]>([])
        let done = DispatchSemaphore(value: 0)
    }

    /// A Robot 24 signal (our encoder does not send it): VIS 4, then 120
    /// lines of 200 ms, a plain picture.
    private static func robot24() -> [Int16] {
        var out: [Int16] = []
        var phase = 0.0
        func tone(_ f: Double, _ ms: Double) {
            for _ in 0 ..< Int((ms / 1000 * 16_000).rounded()) {
                phase += 2 * .pi * f / 16_000
                out.append(Int16(sin(phase) * 20_000))
            }
        }
        tone(1900, 300); tone(1200, 10); tone(1900, 300); tone(1200, 30)
        var ones = 0
        for b in 0 ..< 7 { let bit = (4 >> b) & 1; ones += bit; tone(bit == 1 ? 1100 : 1300, 30) }
        tone(ones % 2 == 1 ? 1100 : 1300, 30)
        tone(1200, 30)
        for _ in 0 ..< 120 {
            tone(1200, 9); tone(1500, 3)
            tone(2000, 88)                         // Y
            tone(1500, 4.5); tone(1900, 1.5)
            tone(1900, 44)                         // R-Y
            tone(2300, 4.5); tone(1900, 1.5)
            tone(1900, 44)                         // B-Y
        }
        return out
    }

    func testRobot24LiveRows() throws {
        let audio = [Int16](repeating: 0, count: 16_000) + Self.robot24()
        let log = Log()
        let rx = SSTVReceiver { e in
            log.events.withLock { $0.append(e) }
            if case .finished = e { log.done.signal() }
        }
        rx.startAuto()
        var i = 0
        while i < audio.count { rx.process(Array(audio[i ..< min(i + 320, audio.count)])); i += 320 }
        for _ in 0 ..< 400 { rx.process([Int16](repeating: 0, count: 320)) }
        _ = log.done.wait(timeout: .now() + 60)
        var started: SSTVMode?
        var indices = Set<Int>()
        for e in log.events.withLock({ $0 }) {
            if case .started(_, let m, _) = e { started = m }
            if case .rows(_, let r) = e { indices.formUnion(r.map(\.index)) }
        }
        XCTAssertEqual(started?.name, "Robot 24")
        XCTAssertEqual(indices, Set(0 ..< 240))
    }

    /// Two pictures one after the other: the second VIS can start before
    /// the first capture ends (the capture runs a little past the picture).
    /// It must not be lost, whatever the pause, and with no pause at all
    /// or the second starting in the last seconds of the first.
    func testBackToBack() throws {
        let mode = try XCTUnwrap(SSTVMode.transmit.first { $0.name == "Robot 36" })
        var rgb = [UInt8](repeating: 0, count: 320 * 240 * 3)
        for i in 0 ..< 320 * 240 { rgb[i * 3] = UInt8(i % 320 * 255 / 320); rgb[i * 3 + 1] = 128; rgb[i * 3 + 2] = 60 }
        let pic = try XCTUnwrap(SSTVEncoder.encode(rgb: rgb, width: 320, height: 240, mode: mode))
        let lead = [Int16](repeating: 0, count: 16_000)
        for gap in [-2.0, 0.0, 0.3] {
            let first = gap >= 0 ? pic + [Int16](repeating: 0, count: Int(gap * 16_000))
                                 : Array(pic[0 ..< pic.count + Int(gap * 16_000)])
            let audio = lead + first + pic
            let log = Log()
            let rx = SSTVReceiver { e in
                log.events.withLock { $0.append(e) }
                if case .finished = e { log.done.signal() }
            }
            rx.startAuto()
            var i = 0
            while i < audio.count { rx.process(Array(audio[i ..< min(i + 320, audio.count)])); i += 320 }
            for _ in 0 ..< 600 { rx.process([Int16](repeating: 0, count: 320)) }
            for _ in 0 ..< 2 { _ = log.done.wait(timeout: .now() + 60) }
            var starts = 0
            var images: [SSTVImage] = []
            for e in log.events.withLock({ $0 }) {
                if case .started = e { starts += 1 }
                if case .finished(_, let img?) = e { images.append(img) }
            }
            XCTAssertEqual(starts, 2, "gap \(gap)")
            XCTAssertEqual(images.count, 2, "gap \(gap)")
            // The second one is the picture sent.
            if let img = images.last {
                let q = (120 * img.width + 160) * 3
                XCTAssertEqual(Double(img.rgb[q]), 127, accuracy: 25, "gap \(gap)")
                XCTAssertEqual(Double(img.rgb[q + 1]), 128, accuracy: 25, "gap \(gap)")
                XCTAssertEqual(Double(img.rgb[q + 2]), 60, accuracy: 25, "gap \(gap)")
            }
        }
    }

    /// A second station starts over the picture coming in, which goes on
    /// underneath at the same level: the split must happen.
    func testRestartOverAnotherPicture() throws {
        let mode = try XCTUnwrap(SSTVMode.transmit.first { $0.name == "Robot 36" })
        var rgb = [UInt8](repeating: 0, count: 320 * 240 * 3)
        for i in 0 ..< rgb.count { rgb[i] = UInt8((i * 37) % 256) }
        let pic = try XCTUnwrap(SSTVEncoder.encode(rgb: rgb, width: 320, height: 240, mode: mode))
        let startB = 16_000 + 15 * 16_000
        var audio = [Int16](repeating: 0, count: startB + pic.count + 16_000)
        var seed: UInt64 = 1
        for i in 0 ..< audio.count {
            var v = 0.0
            if i >= 16_000, i - 16_000 < pic.count { v += Double(pic[i - 16_000]) / 32768 }
            if i >= startB, i - startB < pic.count { v += Double(pic[i - startB]) / 32768 }
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            v += (Double(seed >> 11) / Double(1 << 53) - 0.5) * 0.2          // some noise
            audio[i] = Int16(max(-32767, min(32767, v * 16_000)))
        }
        let log = Log()
        let rx = SSTVReceiver { e in log.events.withLock { $0.append(e) } }
        rx.startAuto()
        var i = 0
        while i < audio.count { rx.process(Array(audio[i ..< min(i + 320, audio.count)])); i += 320 }
        _ = rx.mode
        let restarts = log.events.withLock { $0 }.filter { if case .restarted = $0 { return true } else { return false } }
        XCTAssertEqual(restarts.count, 1)
    }

    private func picture(_ name: String) throws -> [Int16] {
        let mode = try XCTUnwrap(SSTVMode.transmit.first { $0.name == name })
        var rgb = [UInt8](repeating: 0, count: 320 * 256 * 3)
        for i in 0 ..< 320 * 256 { rgb[i * 3] = UInt8(i % 320 * 255 / 320); rgb[i * 3 + 1] = 128; rgb[i * 3 + 2] = 60 }
        return try XCTUnwrap(SSTVEncoder.encode(rgb: rgb, width: 320, height: 256, mode: mode))
    }

    /// Feeds `audio` (then silence); `step` is called after each block.
    private func feed(_ rx: SSTVReceiver, _ audio: [Int16], step: (Int) -> Void = { _ in }) {
        var i = 0
        while i < audio.count {
            rx.process(Array(audio[i ..< min(i + 320, audio.count)]))
            i += 320
            step(i)
        }
        for _ in 0 ..< 600 { rx.process([Int16](repeating: 0, count: 320)) }
        _ = rx.mode
    }

    /// Split with a shorter NEW PIC: it is over first, OLD PIC is the
    /// picture again (promoted), and both are decoded.
    func testNewOverFirstPromotesOld() throws {
        let old = try picture("Martin M2"), new = try picture("Robot 36")
        let lead = [Int16](repeating: 0, count: 16_000)
        let audio = lead + Array(old[0 ..< 10 * 16_000]) + new + [Int16](repeating: 0, count: 20 * 16_000)
        let log = Log()
        let rx = SSTVReceiver { e in log.events.withLock { $0.append(e) } }
        rx.startAuto()
        feed(rx, audio)
        Thread.sleep(forTimeInterval: 3)
        var restart: (Int, Int)?, promoted: Int?, finished: [Int] = []
        for e in log.events.withLock({ $0 }) {
            if case .restarted(let o, let n, _) = e { restart = (o, n) }
            if case .promoted(let id) = e { promoted = id }
            if case .finished(let id, _?) = e { finished.append(id) }
        }
        let r = try XCTUnwrap(restart)
        XCTAssertEqual(promoted, r.0)
        XCTAssertEqual(Set(finished), [r.0, r.1])
        XCTAssertFalse(rx.isSplit)
    }

    /// Split; OLD PIC's capture over (being decoded), then Discard New: NEW
    /// PIC stops at once and is not decoded; OLD PIC is decoded.
    func testDiscardNewAfterOldIsOver() throws {
        let old = try picture("Robot 36"), new = try picture("Martin M2")
        let lead = [Int16](repeating: 0, count: 16_000)
        let audio = lead + Array(old[0 ..< 10 * 16_000]) + new
        let log = Log()
        let ids = Mutex<(Int, Int)?>(nil)
        let rx = SSTVReceiver { e in
            log.events.withLock { $0.append(e) }
            if case .restarted(let o, let n, _) = e { ids.withLock { $0 = (o, n) } }
        }
        rx.startAuto()
        var sawSplit = false, done = false
        feed(rx, audio) { _ in
            guard !done else { return }
            let split = rx.isSplit                  // waits for the receiver's queue
            guard let p = ids.withLock({ $0 }) else { return }
            if split { sawSplit = true; return }
            if sawSplit { rx.discard(id: p.1); done = true }      // OLD over: the split is gone
        }
        Thread.sleep(forTimeInterval: 3)
        let p = try XCTUnwrap(ids.withLock { $0 })
        XCTAssertTrue(done)
        let finished = log.events.withLock { $0 }.compactMap { e -> Int? in if case .finished(let id, _) = e { return id } else { return nil } }
        XCTAssertEqual(finished, [p.0])
        XCTAssertFalse(rx.isReceivingPicture)
    }
}

