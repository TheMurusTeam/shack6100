import XCTest
@testable import X6100Kit

final class BandActivityTests: XCTestCase {
    private func spot(_ khz: Double, _ call: String, by spotter: String) -> DXSpot {
        DXSpot(frequency: Int(khz * 1000), call: call, spotter: spotter, comment: "", mode: nil, source: .rbn, time: Date())
    }

    func testCounts() throws {
        let spots = [
            spot(14_025, "W1AW", by: "DL8LAS-#"),     // NA on 20 m, heard in EU
            spot(14_074, "K1JT", by: "IK4VET-#"),     // NA on 20 m, heard in EU
            spot(7_030, "JA1ABC", by: "OH6BG-#"),     // AS on 40 m, heard in EU
            spot(21_020, "VK2XY", by: "W3LPL-#"),     // heard in NA: elsewhere
            spot(5_000, "IZ1ABC", by: "DL1AA"),       // not a band
        ]
        let a = BandActivity(spots: spots, from: "EU")
        let b20 = try XCTUnwrap(BandActivity.bands.firstIndex { $0.meters == 20 })
        let na = try XCTUnwrap(BandActivity.continents.firstIndex(of: "NA"))
        XCTAssertEqual(a.counts[b20][na], 2)
        XCTAssertEqual(a.total, 3)
        XCTAssertEqual(a.elsewhere, 1)
        XCTAssertEqual(a.busiest?.meters, 20)
        XCTAssertEqual(a.busiest?.continent, "NA")
        // Every spotter: VK on 15 m too.
        XCTAssertEqual(BandActivity(spots: spots, from: nil).total, 4)
        XCTAssertEqual(BandActivity.baseCall("DL8LAS-#"), "DL8LAS")
    }
}
