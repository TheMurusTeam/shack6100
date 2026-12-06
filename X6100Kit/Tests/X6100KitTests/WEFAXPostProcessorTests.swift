import XCTest
@testable import X6100Kit

/// WEFAX Post Proc. with the firmware's model (Shared/Resources/wefax_pp.bin
/// of the repository, as in the app).
final class WEFAXPostProcessorTests: XCTestCase {
    private func model() throws -> WEFAXPostProcessor {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Shared/Resources/wefax_pp.bin")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("no model at \(url.path)") }
        return try XCTUnwrap(WEFAXPostProcessor(modelURL: url))
    }

    /// A chart: white, black lines 2-3 px wide, a block of bold "text";
    /// noise: black specks (1-2 px) on the white, as a weak fax has.
    private func chart(width: Int, height: Int, specks: Double) -> (clean: [UInt8], noisy: [UInt8]) {
        var clean = [UInt8](repeating: 255, count: width * height)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let line = (x + 2 * y) % 97 < 3 || y % 61 < 3
                let text = x > 40 && x < 200 && y > 24 && y < 52 && (x / 6) % 2 == 0 && (y / 7) % 2 == 0
                if line || text { clean[y * width + x] = 0 }
            }
        }
        var noisy = clean
        var seed: UInt64 = 7
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        for y in 0 ..< height - 1 {
            for x in 0 ..< width - 1 where rnd() < specks {
                noisy[y * width + x] = 0
                if rnd() < 0.5 { noisy[y * width + x + 1] = 0 }
            }
        }
        return (clean, noisy)
    }

    /// Black specks left on the white of `clean`, and black of `clean` kept.
    private static func score(_ out: [UInt8], _ noisy: [UInt8], _ clean: [UInt8]) -> (specksLeft: Double, blackKept: Double) {
        var specks = 0, left = 0, black = 0, kept = 0
        for i in clean.indices {
            if clean[i] == 0 { black += 1; if out[i] < 128 { kept += 1 } }
            else if noisy[i] < 128 { specks += 1; if out[i] < 128 { left += 1 } }
        }
        return (Double(left) / Double(max(specks, 1)), Double(kept) / Double(max(black, 1)))
    }

    func testModelLoads() throws {
        let m = try model()
        XCTAssertEqual(m.base, 16)
        XCTAssertGreaterThan(m.multiplyAdds(width: 1809, height: 1200), 1e9)
    }

    /// The network takes most of the specks away and keeps the chart.
    func testCleansSpecks() throws {
        let m = try model()
        let w = 320, h = 192
        let (clean, noisy) = chart(width: w, height: h, specks: 0.01)
        let t0 = Date()
        let out = try XCTUnwrap(m.run(gray: noisy, width: w, height: h))
        let s = Date().timeIntervalSince(t0)
        let r = Self.score(out, noisy, clean)
        print(String(format: "WEFAX PP %dx%d: %.2f s (%.2f G MAC/s, NEON %@), specks left %.1f%%, black kept %.1f%%",
                     w, h, s, m.multiplyAdds(width: w, height: h) / s / 1e9, WEFAXPostProcessor.hasNEON ? "yes" : "no",
                     r.specksLeft * 100, r.blackKept * 100))
        XCTAssertLessThan(r.specksLeft, 0.5)
        XCTAssertGreaterThan(r.blackKept, 0.9)
        XCTAssertEqual(WEFAXPostProcessor.progress, 1, accuracy: 0.01)
    }

    /// The NEON loop and the plain C loop give the same fax.
    func testNEONMatchesPlainC() throws {
        let m = try model()
        let (_, noisy) = chart(width: 128, height: 96, specks: 0.01)
        let a = try XCTUnwrap(m.run(gray: noisy, width: 128, height: 96))
        let b = try XCTUnwrap(m.run(gray: noisy, width: 128, height: 96, plainC: true))
        XCTAssertLessThanOrEqual(zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0, 1)
    }

    func testBadArguments() throws {
        let m = try model()
        XCTAssertNil(m.run(gray: [0, 0], width: 4, height: 4))
    }
}
