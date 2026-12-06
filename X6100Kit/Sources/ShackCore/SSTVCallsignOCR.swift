import Foundation
import X6100Kit
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

/// Callsign OCR of SSTV pictures for the app: the 1KO125 firmware's reader
/// (SSTVCallsignReader), its files (sstv_ocr.bin, cty.dat) in the app's
/// resources. Always on the original picture (NAME.png for NAME_dn.png, as
/// the radio). One reading at a time, off the main thread; when readings
/// are asked one after the other, only the last one answers.
@MainActor
public final class SSTVCallsignOCR {
    public static let shared = SSTVCallsignOCR()

    /// The reader, loaded once, used only on `queue`.
    private final class Holder: @unchecked Sendable {
        var reader: SSTVCallsignReader?
        var failed = false
    }

    private let holder = Holder()
    private let queue = DispatchQueue(label: "SSTVCallsignOCR", qos: .userInitiated)
    private var generation = 0
    private var completion: (@MainActor (SSTVCallsignReader.Result?) -> Void)?

    private init() {}

    /// Loads the networks in the background (when SSTV opens).
    public func prepare() {
        let holder = holder
        queue.async { Self.load(holder) }
    }

    /// Reads the callsigns on the picture at `url` (its original); `own`:
    /// the operator's callsign, never suggested. `completion` on the main
    /// thread (nil: picture or files not readable), unless another reading
    /// was asked meanwhile.
    public func read(_ url: URL, own: String?, completion: @escaping @MainActor (SSTVCallsignReader.Result?) -> Void) {
        generation += 1
        let g = generation
        self.completion = completion
        let holder = holder, file = Self.original(of: url), ref = WeakRef(self)
        queue.async {
            Self.load(holder)
            let result = holder.reader.flatMap { reader in
                Self.rgb(file).flatMap { reader.read(rgb: $0.rgb, width: $0.width, height: $0.height, own: own) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self = ref.value, g == self.generation, let done = self.completion else { return }
                    self.completion = nil
                    done(result)
                }
            }
        }
    }

    /// NAME.png for NAME_dn.png (the ML-denoised copy), when it is there.
    nonisolated public static func original(of url: URL) -> URL {
        let ext = url.pathExtension, base = url.deletingPathExtension().lastPathComponent
        guard base.hasSuffix("_dn") else { return url }
        let o = url.deletingLastPathComponent().appendingPathComponent(String(base.dropLast(3)))
            .appendingPathExtension(ext)
        return FileManager.default.fileExists(atPath: o.path) ? o : url
    }

    nonisolated private static func load(_ holder: Holder) {
        guard holder.reader == nil, !holder.failed else { return }
        guard let model = Bundle.main.url(forResource: "sstv_ocr", withExtension: "bin"),
              let cty = Bundle.main.url(forResource: "cty", withExtension: "dat"),
              let reader = SSTVCallsignReader(model: model, cty: cty) else {
            holder.failed = true
            return
        }
        holder.reader = reader
    }

    /// The picture's pixels, RGB 3 bytes each.
    nonisolated private static func rgb(_ url: URL) -> (rgb: [UInt8], width: Int, height: Int)? {
        #if canImport(ImageIO)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ok = rgba.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var out = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            out[i * 3] = rgba[i * 4]
            out[i * 3 + 1] = rgba[i * 4 + 1]
            out[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return (out, w, h)
        #else
        return nil
        #endif
    }
}
