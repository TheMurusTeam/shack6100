import SSTVLib

/// The quality bars of the 1KO125 firmware's SSTV RX (Auto RX): each time
/// 16 more rows of the picture are in, the band gets a quality,
/// 100 × (1 − garbage probability) of its 16 rows with the 16 before them
/// (the firmware's garbage model); the mean is shown from the second band on.
public struct SSTVQuality: Sendable {
    public static let bandRows = 16

    public enum Level: Sendable { case good, fair, poor }

    /// The quality (0…100) of each band measured so far, top to bottom.
    public private(set) var bands: [Float] = []
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// How many bands the picture has (one segment each).
    public var bandCount: Int { height / Self.bandRows }

    /// The mean of the bands, nil before the second band (as the radio).
    public var mean: Int? {
        bands.count >= 2 ? Int(bands.reduce(0, +) / Float(bands.count) + 0.5) : nil
    }

    public static func level(_ q: Float) -> Level { q >= 70 ? .good : q >= 30 ? .fair : .poor }

    /// Measures the bands that `rowsDrawn` rows of `rgb` (width × height × 3)
    /// complete. True if a band was added.
    @discardableResult
    public mutating func update(rgb: [UInt8], rowsDrawn: Int) -> Bool {
        guard width >= 2, rgb.count >= width * height * 3 else { return false }
        var added = false
        while bands.count < bandCount, rowsDrawn >= (bands.count + 1) * Self.bandRows {
            let i = bands.count
            let r0 = max(0, i * Self.bandRows - Self.bandRows)
            let r1 = (i + 1) * Self.bandRows
            let p = rgb.withUnsafeBufferPointer {
                sstv_garbage_prob($0.baseAddress! + r0 * width * 3, Int32(width), Int32(r1 - r0))
            }
            guard p >= 0 else { break }
            bands.append(Float(100 * (1 - p)))
            added = true
        }
        return added
    }

    /// The garbage probability (0…1) of a whole picture, as the firmware's
    /// discard; nil if it is too small (under 34 rows).
    public static func garbageProbability(rgb: [UInt8], width: Int, height: Int) -> Double? {
        guard width >= 2, height >= 34, rgb.count >= width * height * 3 else { return nil }
        let p = rgb.withUnsafeBufferPointer { sstv_garbage_prob($0.baseAddress!, Int32(width), Int32(height)) }
        return p >= 0 ? p : nil
    }
}
