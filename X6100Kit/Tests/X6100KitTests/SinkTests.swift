import XCTest
@testable import X6100Kit

final class SinkTests: XCTestCase {
    /// The sink is read on every packet: it must not grow (it once did, by
    /// re-wrapping the stored closure, until the stack overflowed).
    func testManyPackets() {
        final class Count: @unchecked Sendable { var n = 0 }
        let count = Count()
        let r = AudioReceiver()
        r.setSink { _ in count.n += 1 }
        let done = expectation(description: "done")
        // On a secondary thread, whose stack is small like the transport's.
        let t = Thread {
            for i in 0..<200_000 { r.receive([0, 0], sequence: UInt16(truncatingIfNeeded: i)) }
            done.fulfill()
        }
        t.stackSize = 512 * 1024
        t.start()
        wait(for: [done], timeout: 120)
        XCTAssertEqual(count.n, 200_000)
    }
}
