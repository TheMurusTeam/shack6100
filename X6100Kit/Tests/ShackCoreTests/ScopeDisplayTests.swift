import XCTest
import X6100Kit
@testable import ShackCore

final class ScopeDisplayTests: XCTestCase {
    private func frame(lower: Int, span: Int = 10_000, values: [UInt8]) -> ScopeFrame {
        ScopeFrame(mode: .center, lowerEdge: lower, upperEdge: lower + span, outOfRange: false, values: values)
    }

    func testBandAndNiceStep() {
        let g = ScopeGeometry(lower: 7_000_000, upper: 7_100_000)
        XCTAssertEqual(g.band(7_010_000...7_020_000, width: 1000), 100...200)
        XCTAssertEqual(g.band(6_990_000...7_005_000, width: 1000), 0...50)
        XCTAssertNil(g.band(6_000_000...6_500_000, width: 1000))
        XCTAssertEqual(ScopeGeometry.niceStep(12_500), 20_000)
        XCTAssertEqual(ScopeGeometry.niceStep(4_000), 5_000)
        XCTAssertEqual(ScopeGeometry.niceStep(1_000), 1_000)
    }

    func testSpectrumTraceSmoothsSameSpanOnly() {
        var t = SpectrumTrace()
        t.add(frame(lower: 7_000_000, values: [0, 100]))
        XCTAssertEqual(t.values, [0, 100])
        t.add(frame(lower: 7_000_000, values: [100, 100]))
        XCTAssertEqual(t.values, [50, 100])
        t.add(frame(lower: 7_005_000, values: [200, 0]))     // tuned: new trace
        XCTAssertEqual(t.values, [200, 0])
        XCTAssertEqual(t.geometry, ScopeGeometry(lower: 7_005_000, upper: 7_015_000))
        t.clear()
        XCTAssertNil(t.geometry)
        XCTAssertTrue(t.values.isEmpty)
    }

    func testSpectrumTraceZoom() {
        var t = SpectrumTrace()
        t.add(frame(lower: 7_000_000, span: 25_000, values: [1, 2]))
        XCTAssertEqual(t.zoom, 4)
    }

    /// Tuned up by two bins: the old row moves two columns left, so a
    /// signal keeps its frequency.
    func testWaterfallShiftsWithTuning() {
        let h = WaterfallHistory(historyRows: 4)
        let bin = 1_000          // 10 bins over 10 kHz
        var values = [UInt8](repeating: 0, count: 10)
        values[5] = 200
        h.add(frame(lower: 7_000_000, values: values))
        let hot = WaterfallPalette.color(200)
        XCTAssertEqual(Array(h.row(0))[5], hot)

        h.add(frame(lower: 7_000_000 + 2 * bin, values: [UInt8](repeating: 0, count: 10)))
        XCTAssertEqual(h.geometry, ScopeGeometry(lower: 7_002_000, upper: 7_012_000))
        let old = Array(h.row(1))
        XCTAssertEqual(old[3], hot)
        XCTAssertNotEqual(old[5], hot)
        XCTAssertEqual(old[9], WaterfallPalette.black)   // came in from the right
    }

    /// A wobble under 1.5 bins does not move the history.
    func testWaterfallIgnoresSmallWobble() {
        let h = WaterfallHistory(historyRows: 4)
        h.add(frame(lower: 7_000_000, values: [UInt8](repeating: 50, count: 10)))
        h.add(frame(lower: 7_001_000, values: [UInt8](repeating: 50, count: 10)))
        XCTAssertEqual(h.geometry, ScopeGeometry(lower: 7_000_000, upper: 7_010_000))
    }

    func testWaterfallResetsOnNewSpan() {
        let h = WaterfallHistory(historyRows: 4)
        h.add(frame(lower: 7_000_000, values: [UInt8](repeating: 200, count: 10)))
        h.add(frame(lower: 7_000_000, span: 5_000, values: [UInt8](repeating: 0, count: 10)))
        XCTAssertEqual(Array(h.row(1)), [UInt32](repeating: WaterfallPalette.black, count: 10))
        h.clear()
        XCTAssertNil(h.geometry)
        XCTAssertTrue(h.row(0).isEmpty)
    }
}
