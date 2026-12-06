import Foundation

/// A QSO for the log.
public struct LoggedQSO: Equatable, Sendable {
    public var call: String
    public var grid: String?
    /// "FT8", "FT4", "FT2".
    public var mode: String
    public var reportSent: String?
    public var reportReceived: String?
    public var timeOn: Date
    public var timeOff: Date
    /// The frequency of the signal (dial + audio), Hz.
    public var frequency: Int
    public var myCall: String
    public var myGrid: String?

    public init(call: String, grid: String?, mode: String, reportSent: String?, reportReceived: String?,
                timeOn: Date, timeOff: Date, frequency: Int, myCall: String, myGrid: String?) {
        self.call = call
        self.grid = grid
        self.mode = mode
        self.reportSent = reportSent
        self.reportReceived = reportReceived
        self.timeOn = timeOn
        self.timeOff = timeOff
        self.frequency = frequency
        self.myCall = myCall
        self.myGrid = myGrid
    }
}

/// A log in ADIF (the format of the radio's FT8 log, ft8_log.adi, and of
/// WSJT-X): a header, then one record per QSO, added at the end of the file.
public enum ADIFLog {
    public static let ft8FileName = "ft8_log.adi"

    /// The FT8 (FT4, FT2) log of the app.
    public static var ft8URL: URL { StorageFolders.logs.appendingPathComponent(ft8FileName) }

    /// Posted on the main thread after a QSO was written (object: the file).
    public static let didAppend = Notification.Name("X6100ADIFLogDidAppend")

    /// "<CALL:5>K1ABC "
    static func field(_ name: String, _ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        return "<\(name):\(value.utf8.count)>\(value) "
    }

    static let header: String = {
        "Shack 6100 log\n" + field("ADIF_VER", "3.1.4") + field("PROGRAMID", "Shack 6100") + "\n<EOH>\n"
    }()

    /// The ADIF band of a frequency ("20m"), nil outside the amateur bands.
    public static func band(for hz: Int) -> String? {
        let bands: [(String, Int, Int)] = [
            ("2190m", 135_700, 137_800), ("630m", 472_000, 479_000), ("160m", 1_800_000, 2_000_000),
            ("80m", 3_500_000, 4_000_000), ("60m", 5_060_000, 5_450_000), ("40m", 7_000_000, 7_300_000),
            ("30m", 10_100_000, 10_150_000), ("20m", 14_000_000, 14_350_000), ("17m", 18_068_000, 18_168_000),
            ("15m", 21_000_000, 21_450_000), ("12m", 24_890_000, 24_990_000), ("10m", 28_000_000, 29_700_000),
            ("6m", 50_000_000, 54_000_000), ("4m", 70_000_000, 71_000_000),
        ]
        return bands.first { hz >= $0.1 && hz <= $0.2 }?.0
    }

    /// One record, ending with <EOR> and a new line.
    public static func record(_ q: LoggedQSO) -> String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(identifier: "UTC")
        date.dateFormat = "yyyyMMdd"
        let time = DateFormatter()
        time.locale = date.locale
        time.timeZone = date.timeZone
        time.dateFormat = "HHmmss"
        // ADIF: FT8 is a mode, FT4 (and FT2) submodes of MFSK.
        let mode = q.mode == "FT8" ? "FT8" : "MFSK"
        let submode = q.mode == "FT8" ? nil : q.mode
        var s = field("CALL", q.call.uppercased())
        s += field("GRIDSQUARE", q.grid)
        s += field("MODE", mode)
        s += field("SUBMODE", submode)
        s += field("RST_SENT", q.reportSent)
        s += field("RST_RCVD", q.reportReceived)
        s += field("QSO_DATE", date.string(from: q.timeOn))
        s += field("TIME_ON", time.string(from: q.timeOn))
        s += field("QSO_DATE_OFF", date.string(from: q.timeOff))
        s += field("TIME_OFF", time.string(from: q.timeOff))
        s += field("BAND", band(for: q.frequency))
        s += field("FREQ", String(format: "%.6f", Double(q.frequency) / 1_000_000))
        s += field("STATION_CALLSIGN", q.myCall.uppercased())
        s += field("MY_GRIDSQUARE", q.myGrid)
        return s + "<EOR>\n"
    }

    /// Adds a QSO at the end of `url` (made with its header the first
    /// time). Off the main thread; `didAppend` on the main thread.
    public static func append(_ q: LoggedQSO, to url: URL = ft8URL) {
        let text = record(q)
        DispatchQueue.global(qos: .utility).async {
            if write(text, to: url) {
                DispatchQueue.main.async { NotificationCenter.default.post(name: didAppend, object: url) }
            }
        }
    }

    @discardableResult
    static func write(_ text: String, to url: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) {
                try Data(header.utf8).write(to: url)
            }
            let h = try FileHandle(forWritingTo: url)
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: Data(text.utf8))
            return true
        } catch {
            return false
        }
    }

    /// The log's file, made (with its header) if there is none yet.
    public static func ensure(_ url: URL = ft8URL) -> URL {
        if !FileManager.default.fileExists(atPath: url.path) { write("", to: url) }
        return url
    }
}
