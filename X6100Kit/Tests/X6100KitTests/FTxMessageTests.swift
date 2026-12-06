import Synchronization
import XCTest
@testable import X6100Kit

final class FTxMessageTests: XCTestCase {
    func testCQ() {
        let m = FTxMessage("CQ IK1ABC JN45")
        XCTAssertEqual(m.kind, .cq)
        XCTAssertNil(m.modifier)
        XCTAssertEqual(m.from, "IK1ABC")
        XCTAssertEqual(m.grid, "JN45")

        let dx = FTxMessage("CQ DX R6WA LN32")
        XCTAssertEqual(dx.modifier, "DX")
        XCTAssertEqual(dx.from, "R6WA")
        XCTAssertEqual(dx.grid, "LN32")

        let pota = FTxMessage("CQ POTA K1ABC")
        XCTAssertEqual(pota.modifier, "POTA")
        XCTAssertEqual(pota.from, "K1ABC")
        XCTAssertNil(pota.grid)
    }

    func testDirected() {
        let m = FTxMessage("IK1ABC DL2XYZ JO62")
        XCTAssertEqual(m.kind, .directed)
        XCTAssertEqual(m.to, "IK1ABC")
        XCTAssertEqual(m.from, "DL2XYZ")
        XCTAssertEqual(m.grid, "JO62")
        XCTAssertTrue(m.isAddressed(to: "IK1ABC/P"))
        XCTAssertFalse(m.isSignOff)

        let r = FTxMessage("OH3NIV ZS6S R-03")
        XCTAssertNil(r.grid)
        XCTAssertEqual(r.extra, "R-03")

        XCTAssertTrue(FTxMessage("K1ABC <EA8/DL1XYZ> RR73").isSignOff)
        XCTAssertEqual(FTxMessage("K1ABC <EA8/DL1XYZ> RR73").from, "EA8/DL1XYZ")
        XCTAssertTrue(FTxMessage("K1ABC <EA8/DL1XYZ> RR73").isSent(by: "DL1XYZ"))
        XCTAssertNil(FTxMessage("K1ABC DL1XYZ RR73").grid)
    }

    func testOther() {
        XCTAssertEqual(FTxMessage("TNX BOB 73 GL").kind, .other)
    }
}

final class FTxReceiverTests: XCTestCase {
    func testClockIgnoresJitter() {
        var c = SampleClock(rate: 16_000)
        // 320-sample packets every 20 ms, arriving 0–30 ms late.
        var t = 1000.0
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            t += 0.02
            _ = c.add(320, arrival: t + Double.random(in: 0...0.03, using: &rng))
        }
        XCTAssertEqual(c.endTime, t, accuracy: 0.005)
    }

    /// Two FT8 slots of audio with a message in the second: decoded once,
    /// with the right slot start.
    func testDecodesSlot() {
        let got = Mutex<[FTxSlotResult]>([])
        let done = expectation(description: "decoded")
        let rx = FTxReceiver { r in
            got.withLock { $0.append(r) }
            if !r.decodes.isEmpty { done.fulfill() }
        }
        let rate = 16_000
        let start = 1_800_000_000.0          // a slot boundary (multiple of 15 s)
        XCTAssertEqual(start.truncatingRemainder(dividingBy: 15), 0)
        var audio = [Float](repeating: 0, count: rate * 32)
        let msg = FTxModulator.audio(for: "CQ IK1ABC JN45", protocol: .ft8, frequency: 1000)!
        let at = rate * 16 + rate / 2         // 0.5 s into the second slot
        for (i, v) in msg.enumerated() { audio[at + i] = 0.2 * v }
        var rng = SystemRandomNumberGenerator()
        for i in audio.indices { audio[i] += Float.random(in: -0.01...0.01, using: &rng) }

        // Audio from 1 s before the first slot: both slots are complete.
        let first = start - 1
        var n = 0
        while n + 320 <= audio.count {
            let chunk = audio[n..<(n + 320)].map { Int16($0 * 32767) }
            n += 320
            rx.process(chunk, arrival: first + Double(n) / Double(rate))
        }
        wait(for: [done], timeout: 10)
        let results = got.withLock { $0 }
        let hit = results.first { !$0.decodes.isEmpty }!
        XCTAssertEqual(hit.slotStart, start + 15, accuracy: 0.001)
        XCTAssertEqual(hit.decodes.map(\.text), ["CQ IK1ABC JN45"])
        XCTAssertEqual(hit.decodes[0].dt, 0, accuracy: 0.1)
    }
}
