import XCTest
@testable import X6100Kit

/// The callsign reading with the app's files (Shared/Resources, next to the
/// package); skipped where they are not.
final class SSTVCallsignTests: XCTestCase {
    private func reader() throws -> SSTVCallsignReader {
        let res = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../Shared/Resources").standardized
        let model = res.appendingPathComponent("sstv_ocr.bin"), cty = res.appendingPathComponent("cty.dat")
        guard FileManager.default.fileExists(atPath: model.path) else { throw XCTSkip("no sstv_ocr.bin") }
        return try XCTUnwrap(SSTVCallsignReader(model: model, cty: cty))
    }

    /// A 320 x 256 picture (RGB) with "CQ SSTV IU1ABC" at the top and
    /// "UR 595 TNX 73 DE F4NRG" at the bottom, outlined, over a picture.
    func testReadsCallsigns() throws {
        let r = try reader()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sstv_ocr_test", withExtension: "rgb"))
        let rgb = [UInt8](try Data(contentsOf: url))
        let res = try XCTUnwrap(r.read(rgb: rgb, width: 320, height: 256))
        XCTAssertEqual(res.suggestions, ["IU1ABC", "F4NRG"])
        XCTAssertEqual(Set(res.callsigns.map(\.call)), ["IU1ABC", "F4NRG"])
        XCTAssertTrue(res.lines.map(\.text).contains("IU1ABC"))
        XCTAssertEqual(res.lines.count, 4)
        // the operator's own callsign is never suggested
        XCTAssertEqual(r.read(rgb: rgb, width: 320, height: 256, own: "IU1ABC")?.suggestions, ["F4NRG"])
    }

    func testReadsAnEmptyPicture() throws {
        let r = try reader()
        let res = try XCTUnwrap(r.read(rgb: [UInt8](repeating: 30, count: 320 * 256 * 3), width: 320, height: 256))
        XCTAssertEqual(res.suggestions, [])
        XCTAssertEqual(res.callsigns.count, 0)
    }
}
