import XCTest
import Synchronization
@testable import X6100Kit

final class TransmitPacerTests: XCTestCase {
    private final class Collector: Sendable {
        let chunks = Mutex<[[Int16]]>([])
        let finishedAt = Mutex<Double?>(nil)
    }

    func testPacerSendsEverythingInRealTime() {
        let rate = 16_000.0
        let samples = (0..<8_000).map { Int16($0 % 1000) }   // 0.5 s
        let c = Collector()
        let done = expectation(description: "finished")
        let start = DispatchTime.now().uptimeNanoseconds
        let pacer = TransmitPacer(.init(samples: samples, sampleRate: rate, chunk: 320, lead: 0.08),
                                  send: { chunk, _ in c.chunks.withLock { $0.append(chunk) } },
                                  finished: {
            c.finishedAt.withLock { $0 = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 }
            done.fulfill()
        })
        pacer.start()
        // Ahead of time, but only by the lead.
        Thread.sleep(forTimeInterval: 0.2)
        let early = c.chunks.withLock { $0.count }
        XCTAssertGreaterThan(early, 5)
        XCTAssertLessThan(early, 20)          // 0.2 s + 0.08 s ≈ 14 chunks
        wait(for: [done], timeout: 2)
        let chunks = c.chunks.withLock { $0 }
        XCTAssertEqual(chunks.count, 25)      // 8000 / 320
        XCTAssertTrue(chunks.allSatisfy { $0.count == 320 })
        XCTAssertEqual(Array(chunks.joined()), samples)
        let t = c.finishedAt.withLock { $0 } ?? 0
        XCTAssertGreaterThanOrEqual(t, 0.5)
        XCTAssertLessThan(t, 0.7)
    }

    /// A gain changed while playing: ramped over one chunk, then applied.
    func testPacerGain() {
        let samples = [Int16](repeating: 10_000, count: 3_200)
        let c = Collector()
        let done = expectation(description: "finished")
        let gain = TransmitGain(dB: 0)
        gain.set(dB: -6.0206)       // half, before the first chunk
        let pacer = TransmitPacer(.init(samples: samples, sampleRate: 16_000, chunk: 320, lead: 0.08, gain: gain),
                                  send: { chunk, _ in c.chunks.withLock { $0.append(chunk) } },
                                  finished: { done.fulfill() })
        pacer.start()
        wait(for: [done], timeout: 2)
        let chunks = c.chunks.withLock { $0 }
        XCTAssertEqual(Int(chunks[0].first!), 10_000, accuracy: 30)   // ramp from 1…
        XCTAssertEqual(Int(chunks[0].last!), 5_000, accuracy: 2)       // …to 0.5
        XCTAssertTrue(chunks[1...].joined().allSatisfy { abs(Int($0) - 5_000) <= 2 })
    }

    func testPacerPadsTheLastChunk() {
        let samples = [Int16](repeating: 100, count: 500)
        let c = Collector()
        let done = expectation(description: "finished")
        let pacer = TransmitPacer(.init(samples: samples, sampleRate: 16_000, chunk: 320, lead: 0.08),
                                  send: { chunk, _ in c.chunks.withLock { $0.append(chunk) } },
                                  finished: { done.fulfill() })
        pacer.start()
        wait(for: [done], timeout: 2)
        let chunks = c.chunks.withLock { $0 }
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[1].prefix(180), ArraySlice(repeating: 100, count: 180))
        XCTAssertEqual(chunks[1].suffix(140), ArraySlice(repeating: 0, count: 140))
    }

    func testPacerStopsWithoutFinishing() {
        let samples = [Int16](repeating: 1, count: 16_000)   // 1 s
        let c = Collector()
        let finished = expectation(description: "finished")
        finished.isInverted = true
        let pacer = TransmitPacer(.init(samples: samples, sampleRate: 16_000, chunk: 320, lead: 0.08),
                                  send: { chunk, _ in c.chunks.withLock { $0.append(chunk) } },
                                  finished: { finished.fulfill() })
        pacer.start()
        Thread.sleep(forTimeInterval: 0.2)
        pacer.stop()
        let n = c.chunks.withLock { $0.count }
        wait(for: [finished], timeout: 1.2)
        XCTAssertEqual(c.chunks.withLock { $0.count }, n)
        XCTAssertLessThan(n, 50)
    }

    func testPeak() {
        XCTAssertEqual(TransmitPacer.peak([0, -16384, 100]), 0.5)
        XCTAssertEqual(TransmitPacer.peak([]), 0)
    }
}

final class MicGainTests: XCTestCase {
    func testLinearGain() {
        XCTAssertEqual(Radio.linearGain(dB: 0), 1, accuracy: 1e-6)
        XCTAssertEqual(Radio.linearGain(dB: -20), 0.1, accuracy: 1e-6)
        XCTAssertEqual(Radio.linearGain(dB: -6), 0.501, accuracy: 0.001)
        XCTAssertEqual(Radio.linearGain(dB: 10), 3.162, accuracy: 0.001)
    }
}
