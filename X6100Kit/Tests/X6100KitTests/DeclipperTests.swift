import XCTest
import Foundation
@testable import X6100Kit

final class DeclipperTests: XCTestCase {
    /// Narrowband audio (tones between 650 and 950 Hz), peaks about 20,000.
    private func tones(_ n: Int) -> [Double] {
        let freqs = [650.0, 730.0, 810.0, 880.0, 950.0]
        let phases = [0.3, 1.7, 2.9, 0.8, 4.1]
        return (0..<n).map { i in
            var v = 0.0
            for (f, p) in zip(freqs, phases) { v += sin(2 * .pi * f * Double(i) / 16_000 + p) }
            return v * 4_000
        }
    }

    private func feed(_ d: Declipper, _ x: [Int16]) -> [Int16] {
        var out: [Int16] = []
        var i = 0
        while i < x.count { out += d.process(Array(x[i..<min(i + 163, x.count)])); i += 163 }
        return out
    }

    func testRebuildsPositivePeaksClippedByTheRadio() {
        let clean = tones(16_000 * 6)
        let clipped = clean.map { Int16(min($0, 14_000)) }
        let d = Declipper()
        d.setBand(low: 600, high: 1000)
        let out = feed(d, clipped)
        XCTAssertTrue(d.status.active)
        XCTAssertEqual(d.status.ceiling, 14_000)
        XCTAssertGreaterThan(d.status.repaired, 0)
        // After the detector has seen the clipping (the first 2 s), the
        // rebuilt peaks are close to the clean ones.
        let delay = clipped.count - out.count     // samples still held back
        var worstBefore = 0.0, worstAfter = 0.0
        for i in 40_000..<(out.count - 2_000) {
            let truth = clean[i]
            guard truth > 14_000 else { continue }
            worstBefore = max(worstBefore, abs(Double(clipped[i]) - truth))
            worstAfter = max(worstAfter, abs(Double(out[i]) - truth))
        }
        XCTAssertGreaterThan(delay, 0)
        XCTAssertGreaterThan(worstBefore, 3_000)
        XCTAssertLessThan(worstAfter, worstBefore / 3)
    }

    func testLeavesUnclippedAudioAlone() {
        let x = tones(16_000 * 3).map { Int16($0 * 0.5) }      // peaks about 10,000, symmetric
        let d = Declipper()
        d.setBand(low: 600, high: 1000)
        let out = feed(d, x)
        XCTAssertFalse(d.status.active)
        XCTAssertEqual(d.status.repaired, 0)
        XCTAssertEqual(Array(out), Array(x[0..<out.count]))
    }

    func testDisabledPassesThroughAndHandsOnWhatWasWaiting() {
        let x = tones(4_000).map { Int16($0 * 0.5) }
        let d = Declipper()
        let first = d.process(Array(x[0..<2_000]))
        d.isEnabled = false
        let rest = d.process(Array(x[2_000...]))
        XCTAssertEqual(first + rest, x)
    }
}
