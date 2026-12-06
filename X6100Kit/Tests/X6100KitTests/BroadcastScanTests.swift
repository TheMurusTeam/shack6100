import XCTest
@testable import X6100Kit

final class BroadcastScanTests: XCTestCase {
    /// A scope frame around `dial` (100 kHz, 475 bins) with AM stations:
    /// carrier 30 dB over the noise, modulation 10 dB on both sides; and a
    /// bare carrier.
    private func frame(dial: Int, stations: [Int], carriers: [Int]) -> ScopeFrame {
        let n = 475, lower = dial - 50_000, upper = dial + 50_000
        let binHz = Double(upper - lower) / Double(n)
        var dB = [Double](repeating: 20, count: n)          // noise
        for i in 0..<n {
            let f = Double(lower) + (Double(i) + 0.5) * binHz
            for s in stations {
                let d = abs(f - Double(s))
                if d < binHz { dB[i] = 50 } else if d >= 300 && d <= 4000 { dB[i] = max(dB[i], 30) }
            }
            for c in carriers where abs(f - Double(c)) < binHz { dB[i] = 50 }
        }
        return ScopeFrame(mode: .center, lowerEdge: lower, upperEdge: upper, outOfRange: false,
                          values: dB.map { UInt8(min(max($0 / (48.0 / 200), 0), 200)) })
    }

    func testScan() {
        let scan = BroadcastScan()
        var dial = 9_500_000
        var found: [Int] = []
        scan.tune = { dial = $0 }
        scan.message = { m in if m.hasSuffix("kHz") { found.append(dial) } }
        let stations = [9_600_000, 9_640_000, 9_810_000], carriers = [9_700_000]
        var now = 0.0
        func run(_ presses: Int) {
            for _ in 0..<presses {
                scan.next(now: now, dial: dial)
                while scan.isRunning {
                    now += 0.05
                    scan.frame(frame(dial: dial, stations: stations, carriers: carriers))
                    scan.tick(now: now, dial: dial)
                }
            }
        }
        run(3)
        XCTAssertEqual(found, [9_600_000, 9_640_000, 9_810_000])
        XCTAssertEqual(scan.band, 8)               // 31 m
        // Outside the bands: the next band up, from its first channel.
        dial = 10_500_000
        found = []
        scan.next(now: now, dial: dial)
        XCTAssertEqual(scan.band, 9)               // 25 m
        scan.stop(nil)
    }
}
