import Foundation
import X6100Kit
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// What the spectrum and waterfall views of the Mac and the iPad share: the
// data behind the picture. The views only draw it and handle the input.

public extension ScopeGeometry {
    /// Horizontal extent of `range`, clipped to the view; nil when it is
    /// entirely outside the scope span.
    func band(_ range: ClosedRange<Int>, width: CGFloat) -> ClosedRange<CGFloat>? {
        let lo = max(range.lowerBound, lower), hi = min(range.upperBound, upper)
        guard lo < hi, let x1 = x(for: lo, width: width), let x2 = x(for: hi, width: width) else { return nil }
        return x1.rounded()...max(x2.rounded(), x1.rounded() + 1)
    }

    /// 1, 2 or 5 times a power of ten, at least `raw`: the frequency grid.
    static func niceStep(_ raw: Double) -> Double {
        guard raw > 0 else { return 1 }
        let magnitude = pow(10, floor(log10(raw)))
        for m in [1.0, 2.0, 5.0, 10.0] where m * magnitude >= raw {
            return m * magnitude
        }
        return 10 * magnitude
    }
}

public extension Radio {
    /// The RX filter around the dial, as the radio draws it; nil until
    /// frequency, mode and filter are known.
    var rxFilterRange: ClosedRange<Int>? {
        guard let dial = frequency, let mode, let edges = filterEdges else { return nil }
        return edges.radioRange(dial: dial, mode: mode, pitch: cwPitch)
    }
}

/// The spectrum line: the latest scope frame, lightly smoothed.
public struct SpectrumTrace: Sendable {
    public private(set) var geometry: ScopeGeometry?
    /// Amplitudes 0...200 (ScopeFrame.maxValue), one per bin.
    public private(set) var values: [Float] = []
    /// The zoom of the latest frame (1, 2, 4, 8), nil if not a known span.
    public private(set) var zoom: Int?
    /// Weight of the newest frame in the trace.
    public var smoothing: Float = 0.5

    public init() {}

    public mutating func add(_ frame: ScopeFrame) {
        let g = ScopeGeometry(lower: frame.lowerEdge, upper: frame.upperEdge)
        if g != geometry || values.count != frame.values.count {
            values = frame.values.map { Float($0) }
        } else {
            for i in values.indices {
                values[i] += (Float(frame.values[i]) - values[i]) * smoothing
            }
        }
        geometry = g
        zoom = ScopeZoom.zoom(of: frame)
    }

    public mutating func clear() {
        values = []
        geometry = nil
        zoom = nil
    }
}

/// Scope value (0...200) to colour, exactly as the radio colours its own
/// waterfall: the firmware maps dB to 0...255 over the same min..max it
/// maps to 0...200 for CI-V, so index = value * 255 / 200 in its palette.
public enum WaterfallPalette {
    public static func pack(r: UInt8, g: UInt8, b: UInt8) -> UInt32 {
        // Bytes in memory R, G, B, X (little-endian UInt32), matching
        // CGImageAlphaInfo.noneSkipLast with the default byte order.
        UInt32(r) | UInt32(g) << 8 | UInt32(b) << 16 | 0xFF00_0000
    }

    public static let black = pack(r: 0, g: 0, b: 0)

    private static func table(_ palette: [UInt32]) -> [UInt32] {
        (0...Int(ScopeFrame.maxValue)).map { v in
            let rgb = palette[min(Int((Double(v) * 255 / Double(ScopeFrame.maxValue)).rounded()), 255)]
            return pack(r: UInt8((rgb >> 16) & 0xFF), g: UInt8((rgb >> 8) & 0xFF), b: UInt8(rgb & 0xFF))
        }
    }

    private static let gauss = table(WaterfallPalettes.gauss)
    private static let legacy = table(WaterfallPalettes.legacy)

    /// palette: 0 = Gauss (the radio's default), 1 = Legacy.
    public static func color(_ value: UInt8, palette: Int = 0) -> UInt32 {
        let t = palette == 1 ? legacy : gauss
        return t[Int(min(value, ScopeFrame.maxValue))]
    }
}

/// The waterfall's history: rows of colours, newest first, one pixel per
/// scope bin. When the radio is tuned and the span stays the same, the
/// history is shifted sideways so old signals stay at their frequency.
public final class WaterfallHistory {
    public let historyRows: Int
    public private(set) var columns = 0
    /// Frequencies of the history grid (where the columns are).
    public private(set) var geometry: ScopeGeometry?
    /// Colours of new rows: 0 = Gauss (the radio's default), 1 = Legacy.
    public var palette = 0

    /// Lower edge (Hz) of the history grid, and its span.
    private var gridLower: Double = 0
    private var gridSpan = 0
    private var pixels: [UInt32] = []

    public init(historyRows: Int = 512) {
        self.historyRows = historyRows
    }

    public func add(_ frame: ScopeFrame) {
        let n = frame.values.count
        guard n > 0, frame.span > 0 else { return }
        let binWidth = Double(frame.span) / Double(n)

        if n != columns || frame.span != gridSpan {
            reset(columns: n)
            gridLower = Double(frame.lowerEdge)
            gridSpan = frame.span
        }

        // Where the frame sits on the history grid, in columns. The history
        // only moves when it is off by more than a column and a half: real
        // tuning gets there quickly, while a lower edge that wobbles by a
        // couple of hundred Hz (seen with the radio at some frequencies)
        // must not make the whole waterfall jump back and forth.
        var offset = (Double(frame.lowerEdge) - gridLower) / binWidth
        if abs(offset) >= Double(columns) {
            reset(columns: n)
            gridLower = Double(frame.lowerEdge)
            offset = 0
        } else if abs(offset) >= 1.5 {
            let bins = Int(offset.rounded())
            shift(byBins: bins)
            gridLower += Double(bins) * binWidth
            offset -= Double(bins)
        }
        let lower = Int(gridLower.rounded())
        geometry = ScopeGeometry(lower: lower, upper: lower + frame.span)

        // The new row, resampled onto the grid (fractions of a column too),
        // so every signal lands at its own frequency.
        let values = frame.values
        let columns = self.columns, historyRows = self.historyRows, palette = self.palette
        pixels.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            memmove(base + columns, base, (historyRows - 1) * columns * MemoryLayout<UInt32>.size)
            for i in 0..<n {
                let src = min(max(Double(i) - offset, 0), Double(n - 1))
                let j = Int(src)
                let f = src - Double(j)
                var v = Double(values[j])
                if j + 1 < n { v += f * (Double(values[j + 1]) - v) }
                base[i] = WaterfallPalette.color(UInt8(v.rounded()), palette: palette)
            }
        }
    }

    public func clear() {
        geometry = nil
        columns = 0
        gridSpan = 0
        pixels = []
    }

    /// Row `r` (0 = newest).
    public func row(_ r: Int) -> ArraySlice<UInt32> {
        guard r >= 0, r < historyRows, columns > 0 else { return [] }
        return pixels[(r * columns)..<((r + 1) * columns)]
    }

    private func reset(columns n: Int) {
        columns = n
        pixels = [UInt32](repeating: WaterfallPalette.black, count: n * historyRows)
    }

    /// Moves every row by `s` columns so that bins keep their frequency
    /// (positive = tuned up = content moves left). |s| < columns.
    private func shift(byBins s: Int) {
        let columns = self.columns, historyRows = self.historyRows
        let keep = columns - abs(s)
        let size = MemoryLayout<UInt32>.size
        pixels.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for r in 0..<historyRows {
                let row = base + r * columns
                if s > 0 {
                    memmove(row, row + s, keep * size)
                    for i in keep..<columns { row[i] = WaterfallPalette.black }
                } else {
                    memmove(row - s, row, keep * size)
                    for i in 0..<(-s) { row[i] = WaterfallPalette.black }
                }
            }
        }
    }

    #if canImport(CoreGraphics)
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// The newest `rows` rows as an image, newest on top (the first row).
    public func image(rows: Int) -> CGImage? {
        let rows = min(max(rows, 1), historyRows)
        guard columns > 0, pixels.count >= rows * columns else { return nil }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: UnsafeBufferPointer(rebasing: $0[0..<(rows * columns)])) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: columns, height: rows,
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4,
                       space: Self.colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }
    #endif
}
