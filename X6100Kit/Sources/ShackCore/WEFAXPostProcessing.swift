import Foundation
import X6100Kit
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

/// WEFAX Post Proc. for the whole app: saved faxes cleaned one after the
/// other, at low priority, each written as NAME_pp.png next to NAME.png
/// (the fax as received is always kept), as on the radio. It goes on when
/// the WEFAX panel is closed.
///
/// Notifications on the main thread: `progress` (object: the original's
/// URL; userInfo "value": Double 0…1, about once a second) and `finished`
/// (object: the original's URL; userInfo "processed": the NAME_pp.png
/// URL and "seconds": Double, the time it took, or "error": String).
@MainActor
public final class WEFAXPostProcessing {
    public static let shared = WEFAXPostProcessing()

    public static let progress = Notification.Name("X6100WEFAXPostProcProgress")
    public static let finished = Notification.Name("X6100WEFAXPostProcFinished")

    /// The model in the app's resources (the firmware's wefax_pp.bin).
    public nonisolated static let modelName = "wefax_pp"

    private let queue = DispatchQueue(label: "WEFAXPostProcessing", qos: .utility)
    private var timer: Timer?
    /// The fax being cleaned, then those waiting.
    public private(set) var jobs: [URL] = []
    public var current: URL? { jobs.first }

    private nonisolated(unsafe) static var model: WEFAXPostProcessor?

    private init() {}

    /// NAME.png → NAME_pp.png.
    public nonisolated static func processedURL(for original: URL) -> URL {
        let base = original.deletingPathExtension().lastPathComponent
        return original.deletingLastPathComponent().appendingPathComponent(base + "_pp.png")
    }

    /// Cleans a fax just saved as `original`: `gray` its pixels (width ×
    /// height, 0 black … 255 white), as saved.
    public func enqueue(original: URL, gray: [UInt8], width: Int, height: Int) {
        jobs.append(original)
        startTimer()
        queue.async {
            let t0 = Date()
            let result = Self.process(gray: gray, width: width, height: height,
                                      to: Self.processedURL(for: original))
            let seconds = Date().timeIntervalSince(t0)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.done(original, result, seconds) }
            }
        }
    }

    private func done(_ original: URL, _ result: Result<URL, PostProcError>, _ seconds: Double) {
        if let i = jobs.firstIndex(of: original) { jobs.remove(at: i) }
        if jobs.isEmpty { timer?.invalidate(); timer = nil }
        var info: [String: Any] = [:]
        switch result {
        case .success(let url): info["processed"] = url; info["seconds"] = seconds
        case .failure(let e): info["error"] = e.text
        }
        NotificationCenter.default.post(name: Self.finished, object: original, userInfo: info)
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                let m = WEFAXPostProcessing.shared
                guard let url = m.current else { return }
                NotificationCenter.default.post(name: Self.progress, object: url,
                                                userInfo: ["value": WEFAXPostProcessor.progress])
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public struct PostProcError: Error {
        public let text: String
    }

    /// On the queue: the network, then the PNG (written to a .tmp and
    /// renamed, so a half-written NAME_pp.png never shows).
    private nonisolated static func process(gray: [UInt8], width: Int, height: Int,
                                            to url: URL) -> Result<URL, PostProcError> {
        if model == nil {
            guard let file = Bundle.main.url(forResource: modelName, withExtension: "bin"),
                  let m = WEFAXPostProcessor(modelURL: file) else {
                return .failure(PostProcError(text: "no model (\(modelName).bin)"))
            }
            model = m
        }
        guard let out = model?.run(gray: gray, width: width, height: height) else {
            return .failure(PostProcError(text: "stopped or out of memory"))
        }
        #if canImport(ImageIO)
        let tmp = url.appendingPathExtension("tmp")
        guard let provider = CGDataProvider(data: Data(out) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return .failure(PostProcError(text: "cannot create the PNG")) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: tmp)
            return .failure(PostProcError(text: "cannot write the PNG"))
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.moveItem(at: tmp, to: url)
        } catch {
            return .failure(PostProcError(text: error.localizedDescription))
        }
        return .success(url)
        #else
        return .failure(PostProcError(text: "no PNG writer here"))
        #endif
    }
}
