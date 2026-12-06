import Synchronization
import XCTest
@testable import X6100Kit

final class CWTests: XCTestCase {
    func testDecode() {
        let rate = 16_000
        let text = "CQ CQ DE IK1ABC IK1ABC K"
        for (wpm, tone, noise) in [(20.0, 700.0, 0.02), (28.0, 620.0, 0.05)] {
            var x = [Float](repeating: 0, count: rate)          // 1 s of silence first
            x += Morse.audio("VVV " + text + " ", wpm: wpm, tone: tone, sampleRate: rate)
            x += [Float](repeating: 0, count: 2 * rate)
            var g = SystemRandomNumberGenerator()
            for i in x.indices { x[i] += Float.random(in: -1...1, using: &g) * Float(noise) }
            let got = Mutex("")
            let on = Mutex(false)
            let rx = CWReceiver(onText: { s in got.withLock { $0 += s } }, onSignal: { v in on.withLock { $0 = v } })
            var tones: [Float] = []
            var i = 0
            while i < x.count {
                let block = x[i..<min(i + 320, x.count)].map { Int16(max(-1, min(1, $0)) * 32767) }
                rx.process(block)
                if on.withLock({ $0 }) { tones.append(rx.tone) }
                i += 320
            }
            let decoded = got.withLock { $0 }
            XCTAssertTrue(decoded.contains("DE IK1ABC IK1ABC"), "\(wpm) WPM: \(decoded)")
            XCTAssertEqual(Double(rx.wpm), wpm, accuracy: wpm * 0.2)
            // The tone it follows while the signal is there.
            let median = tones.sorted()[tones.count / 2]
            XCTAssertEqual(Double(median), tone, accuracy: 20)
        }
    }
}
