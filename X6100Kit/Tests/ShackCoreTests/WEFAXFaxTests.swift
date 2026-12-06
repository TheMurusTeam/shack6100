import XCTest
@testable import ShackCore
import X6100Kit

final class WEFAXFaxTests: XCTestCase {
    private func row(_ v: UInt8, mark: Int? = nil) -> [UInt8] {
        var r = [UInt8](repeating: v, count: WEFAX.width)
        if let mark { r[mark] = 255 }
        return r
    }

    func testAddSkipsWrongWidths() {
        var fax = WEFAXFax()
        XCTAssertEqual(fax.add([row(0), [1, 2, 3], row(9)]), 2)
        XCTAssertEqual(fax.rowCount, 2)
        XCTAssertEqual(fax.shown.count, 2 * WEFAX.width)
    }

    func testAlignShiftsAroundTheLine() {
        var fax = WEFAXFax()
        fax.add([row(0, mark: 10)])
        XCTAssertTrue(fax.set(align: 5, tilt: 0))
        XCTAssertEqual(fax.shown[15], 255)
        XCTAssertTrue(fax.set(align: -20, tilt: 0))
        XCTAssertEqual(fax.shown[WEFAX.width - 10], 255)
        XCTAssertFalse(fax.set(align: -20, tilt: 0))
    }

    func testTiltFollowsTheRowIndex() {
        var fax = WEFAXFax()
        fax.set(align: 0, tilt: 200)
        let rows = (0 ..< 50).map { _ in row(0, mark: 100) }
        fax.add(rows)
        for i in [0, 49] {
            let shift = WEFAX.tiltShift(row: i, tilt: 200)
            var x = (100 + shift) % WEFAX.width
            if x < 0 { x += WEFAX.width }
            XCTAssertEqual(fax.shown[i * WEFAX.width + x], 255)
        }
    }

    func testOldestRowsGo() {
        var fax = WEFAXFax()
        fax.add((0 ..< WEFAXFax.maxRows + 3).map { _ in row(7) })
        XCTAssertEqual(fax.rowCount, WEFAXFax.maxRows)
        XCTAssertEqual(fax.dropped, 3)
        XCTAssertEqual(fax.shown.count, WEFAXFax.maxRows * WEFAX.width)
        fax.clear()
        XCTAssertEqual(fax.rowCount, 0)
        XCTAssertEqual(fax.dropped, 0)
    }
}
