import Foundation
import WEFAXPPLib

/// WEFAX Post Proc.: the firmware's post-processing network (WEFAXPPLib,
/// wefax_pp.c) on a saved fax, with the firmware's model (wefax_pp.bin).
/// The same code and model as the radio, so the same result.
///
/// One run at a time in the whole app (progress and cancel are global in
/// wefax_pp.c): `run` is blocking and serialized; call it off the main
/// thread.
public final class WEFAXPostProcessor: @unchecked Sendable {
    private let model: OpaquePointer
    private static let runLock = NSLock()

    /// Reads a model file; nil if it cannot be read.
    public init?(modelURL: URL) {
        guard let m = wefax_pp_load(modelURL.path) else { return nil }
        model = m
    }

    deinit { wefax_pp_free(model) }

    /// Channels of the first level (16 for the shipped model).
    public var base: Int { Int(wefax_pp_base(model)) }

    /// Multiply-adds for a fax of `width` × `height` (to tell the time).
    public func multiplyAdds(width: Int, height: Int) -> Double {
        wefax_pp_macs(model, Int32(width), Int32(height), 0)
    }

    /// True if the NEON inner loop is built in (ARM).
    public static var hasNEON: Bool { wefax_pp_has_neon() != 0 }

    /// Progress of the run in course, 0…1.
    public static var progress: Double { Double(wefax_pp_progress) / 1000 }

    /// Stops the run in course (from any thread): it returns nil.
    public static func cancel() { wefax_pp_cancel = 1 }

    /// Threads for a run: the cores but two (the app and the audio keep
    /// theirs), 1…8.
    public static var defaultThreads: Int {
        min(8, max(1, ProcessInfo.processInfo.activeProcessorCount - 2))
    }

    /// Cleans `gray` (width × height, 0 black … 255 white). Nil if stopped
    /// (cancel), out of memory or on bad arguments.
    public func run(gray: [UInt8], width: Int, height: Int, threads: Int = defaultThreads,
                    plainC: Bool = false) -> [UInt8]? {
        guard width >= 8, height >= 8, gray.count >= width * height else { return nil }
        Self.runLock.lock()
        defer { Self.runLock.unlock() }
        wefax_pp_cancel = 0
        wefax_pp_generic = plainC ? 1 : 0
        defer { wefax_pp_generic = 0 }
        var out = [UInt8](repeating: 0, count: width * height)
        let rc = gray.withUnsafeBufferPointer { g in
            out.withUnsafeMutableBufferPointer { o in
                wefax_pp_run(model, g.baseAddress, o.baseAddress, Int32(width), Int32(height), Int32(threads), 0)
            }
        }
        return rc == 0 ? out : nil
    }
}
