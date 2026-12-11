import Foundation
import SSTVOCRLib

/// The callsigns written on a received SSTV picture, read by the 1KO125
/// firmware's networks and rules (SSTVOCRLib). For the reply: the
/// suggestions, the likeliest first, and every callsign found, the surest
/// first (the operator's own always left out).
///
/// Thread safe: one reading at a time (the C keeps its work in statics);
/// `cancelReading` stops the one in progress from any thread.
public final class SSTVCallsignReader: @unchecked Sendable {
    /// A box in the picture as 320 pixels wide (the receiver's width).
    public struct Box: Sendable, Equatable {
        public var x0, y0, x1, y1: Int
        public init(x0: Int, y0: Int, x1: Int, y1: Int) {
            self.x0 = x0; self.y0 = y0; self.x1 = x1; self.y1 = y1
        }
    }

    /// A line of text read.
    public struct Line: Sendable {
        public var text: String
        public var box: Box
    }

    public enum Role: Int, Sendable { case other = 0, sender = 1, addressee = 2 }

    public struct Callsign: Sendable {
        public var call: String
        public var role: Role
        /// How sure, 0…1 (its least sure character).
        public var confidence: Float
        /// A doubtful character changed to the reader's second choice.
        public var isVariant: Bool
    }

    public struct Result: Sendable {
        public var lines: [Line]
        /// For the reply, the likeliest first.
        public var suggestions: [String]
        /// Every callsign found, the surest first.
        public var callsigns: [Callsign]
        /// The reading's time (seconds).
        public var seconds: Double
    }

    private let ocr: OpaquePointer
    private let lock = NSLock()

    /// nil: a file missing or not valid.
    public init?(model: URL, cty: URL) {
        guard let o = sstv_ocr_load(model.path, cty.path) else { return nil }
        ocr = o
    }

    deinit { sstv_ocr_free(ocr) }

    /// Stops the reading in progress (any thread): its `read` returns nil
    /// soon. With none going on, nothing happens.
    public static func cancelReading() {
        sstv_ocr_cancel()
    }

    /// Reads a picture: RGB, 3 bytes a pixel (made 320 wide if it is not).
    /// nil: not readable, or stopped by `cancelReading`.
    public func read(rgb: [UInt8], width: Int, height: Int, own: String? = nil, most: Int = 6,
                     threads: Int = 2) -> Result? {
        guard width > 0, height > 0, rgb.count >= width * height * 3 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let t0 = Date()
        var res = sstv_ocr_result_t()
        let rc = rgb.withUnsafeBufferPointer { p in
            sstv_ocr_read(ocr, p.baseAddress, Int32(width), Int32(height), own ?? "", Int32(most),
                          Int32(threads), &res)
        }
        guard rc == 0 else { return nil }
        return Self.result(res, seconds: Date().timeIntervalSince(t0))
    }

    private static func result(_ res: sstv_ocr_result_t, seconds: Double) -> Result {
        var r = res
        var lines: [Line] = []
        var sugg: [String] = []
        var calls: [Callsign] = []
        withUnsafePointer(to: &r) { p in
            for i in 0..<Int(p.pointee.n_lines) {
                var box = [Int32](repeating: 0, count: 4)
                sstv_ocr_res_line_box(p, Int32(i), &box)
                lines.append(Line(text: String(cString: sstv_ocr_res_line_text(p, Int32(i))),
                                  box: Box(x0: Int(box[0]), y0: Int(box[1]), x1: Int(box[2]), y1: Int(box[3]))))
            }
            for i in 0..<Int(p.pointee.n_sugg) { sugg.append(String(cString: sstv_ocr_res_sugg(p, Int32(i)))) }
            for i in 0..<Int(p.pointee.n_found) {
                var role: Int32 = 0, conf: Float = 0, variant: Int32 = 0
                let call = String(cString: sstv_ocr_res_found(p, Int32(i), &role, &conf, &variant))
                calls.append(Callsign(call: call, role: Role(rawValue: Int(role)) ?? .other,
                                      confidence: conf, isVariant: variant != 0))
            }
        }
        return Result(lines: lines, suggestions: sugg, callsigns: calls, seconds: seconds)
    }
}
