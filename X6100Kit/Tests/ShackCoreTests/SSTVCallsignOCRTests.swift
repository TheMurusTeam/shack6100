import XCTest
@testable import ShackCore

final class SSTVCallsignOCRTests: XCTestCase {
    func testReadsTheOriginalOfADenoisedCopy() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ocr_orig_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let orig = dir.appendingPathComponent("sstv-20261203-120000.png")
        let dn = dir.appendingPathComponent("sstv-20261203-120000_dn.png")
        let lone = dir.appendingPathComponent("sstv-20261203-130000_dn.png")
        for u in [orig, dn, lone] { try Data([1]).write(to: u) }
        XCTAssertEqual(SSTVCallsignOCR.original(of: dn), orig)
        XCTAssertEqual(SSTVCallsignOCR.original(of: orig), orig)
        XCTAssertEqual(SSTVCallsignOCR.original(of: lone), lone)   // no original: the copy itself
    }
}
