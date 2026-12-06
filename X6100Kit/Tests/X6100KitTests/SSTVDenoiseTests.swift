import XCTest
@testable import X6100Kit

/// SSTV Denoise ML with the firmware's model (Shared/Resources/sstv_dnn.bin
/// of the repository, as in the app).
final class SSTVDenoiseTests: XCTestCase {
    private var modelURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Shared/Resources/sstv_dnn.bin")
    }

    private func model() throws -> SSTVNeuralDenoiser {
        guard FileManager.default.fileExists(atPath: modelURL.path) else { throw XCTSkip("no model at \(modelURL.path)") }
        return try XCTUnwrap(SSTVNeuralDenoiser(modelURL: modelURL))
    }

    /// 320 × 256: soft colour gradients and a few blocks.
    private static func picture() -> [UInt8] {
        var rgb = [UInt8](repeating: 0, count: 320 * 256 * 3)
        for y in 0 ..< 256 {
            for x in 0 ..< 320 {
                let i = (y * 320 + x) * 3
                let block = (x / 64 + y / 64) % 2 == 0
                rgb[i] = UInt8(x * 200 / 320 + 30)
                rgb[i + 1] = UInt8(y * 200 / 256 + 30)
                rgb[i + 2] = block ? 200 : 60
            }
        }
        return rgb
    }

    /// Gaussian-like noise (sum of uniforms), sigma ≈ `sigma`.
    private static func noisy(_ rgb: [UInt8], sigma: Double) -> [UInt8] {
        var seed: UInt64 = 11
        func u() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        return rgb.map { v -> UInt8 in
            let sum: Double = u() + u() + u() + u() - 2
            let value: Double = Double(v) + sum * sigma * 1.732
            return UInt8(max(0.0, min(255.0, value.rounded())))
        }
    }

    private static func rms(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var sum = 0.0
        for (x, y) in zip(a, b) { let d = Double(Int(x) - Int(y)); sum += d * d }
        return (sum / Double(a.count)).squareRoot()
    }

    func testNetworkCleansNoise() throws {
        let m = try model()
        let clean = Self.picture()
        var rgb = Self.noisy(clean, sigma: 20)
        let before = Self.rms(rgb, clean)
        let t0 = Date()
        XCTAssertTrue(m.run(&rgb, width: 320, rows: 256))
        let s = Date().timeIntervalSince(t0)
        let after = Self.rms(rgb, clean)
        print(String(format: "SSTV DNN 320x256: %.3f s (%.1f G MAC, NEON %@), rms %.1f -> %.1f",
                     s, m.multiplyAdds(width: 320, height: 256) / 1e9, SSTVNeuralDenoiser.hasNEON ? "yes" : "no", before, after))
        XCTAssertLessThan(after, before * 0.7)
    }

    func testNEONMatchesPlainC() throws {
        let m = try model()
        var a = Self.noisy(Self.picture(), sigma: 15), b = a
        XCTAssertTrue(m.run(&a, width: 320, rows: 64))
        XCTAssertTrue(m.run(&b, width: 320, rows: 64, plainC: true))
        XCTAssertLessThanOrEqual(zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0, 1)
    }

    /// The firmware's rules: ML on a noisy picture; a clean one is left as
    /// it is; without the model, the classic denoiser.
    func testDenoiseModes() throws {
        _ = try model()
        let saved = SSTVNeuralDenoiser.modelURL
        defer { SSTVNeuralDenoiser.modelURL = saved }
        SSTVNeuralDenoiser.modelURL = modelURL

        var noisy = Self.noisy(Self.picture(), sigma: 20)
        XCTAssertEqual(SSTV.denoise(&noisy, width: 320, rows: 256, mode: .ml), .ml)

        var clean = Self.picture()
        XCTAssertEqual(SSTV.denoise(&clean, width: 320, rows: 256, mode: .ml), .off)
        XCTAssertEqual(clean, Self.picture())

        var pic = Self.noisy(Self.picture(), sigma: 20)
        XCTAssertEqual(SSTV.denoise(&pic, width: 320, rows: 256, mode: .classic), .classic)
        XCTAssertEqual(SSTV.denoise(&pic, width: 320, rows: 256, mode: .off), .off)

        SSTVNeuralDenoiser.modelURL = nil
        var fallback = Self.noisy(Self.picture(), sigma: 20)
        XCTAssertEqual(SSTV.denoise(&fallback, width: 320, rows: 256, mode: .ml), .classic)
    }
}
