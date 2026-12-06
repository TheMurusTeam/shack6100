import Foundation

/// Times of a broadcast: "17:36" UTC and in local time.
public enum WEFAXTimes {
    /// The local time of a UTC minute of today ("18:36").
    public static func local(_ minute: Int, now: Date = Date()) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let midnight = utc.startOfDay(for: now)
        let date = midnight.addingTimeInterval(TimeInterval(minute * 60))
        return localFormatter.string(from: date)
    }

    private static let localFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()
}
