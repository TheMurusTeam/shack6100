import XCTest
@testable import ShackCore
import X6100Kit

final class BandMemoryTests: XCTestCase {
    override func setUp() {
        UserDefaults.standard.removeObject(forKey: "BandMemory")
    }

    func testRemembersPerBand() throws {
        let b20 = try XCTUnwrap(QuickBand.all.first { $0.name == "HAM 20m" })
        let b40 = try XCTUnwrap(QuickBand.all.first { $0.name == "HAM 40m" })
        XCTAssertEqual(BandMemory.destination(in: b20).hz, b20.lower)
        XCTAssertNil(BandMemory.destination(in: b20).mode)
        BandMemory.remember(hz: 14_215_000, mode: .usb)
        BandMemory.remember(hz: 7_074_000, mode: .usbData)
        XCTAssertEqual(BandMemory.destination(in: b20).hz, 14_215_000)
        XCTAssertEqual(BandMemory.destination(in: b20).mode, .usb)
        XCTAssertEqual(BandMemory.destination(in: b40).mode, .usbData)
        BandMemory.remember(hz: 14_100_000, mode: .cw)
        XCTAssertEqual(BandMemory.destination(in: b20).hz, 14_100_000)
    }

    func testOutsideTheBandsIsNotKept() {
        BandMemory.remember(hz: 45_000_000, mode: .usb)
        XCTAssertNil(BandMemory.band(at: 45_000_000))
    }
}
