import Foundation
import X6100Kit

/// The DSC calls received, kept on disk across launches: one JSON file
/// (`dsc_calls.json` in StorageFolders.logs), newest first, the newest
/// `keep` only (older ones drop off as new calls come in). At start the
/// app shows the newest `shownAtStart`. Clearing the app's list leaves the
/// file alone.
public final class DSCArchive {
    public static let keep = 200
    public static let shownAtStart = 50

    public let url: URL
    /// Newest first, at most `keep`.
    public private(set) var entries: [DSCEntry] = []

    public static var defaultURL: URL { StorageFolders.logs.appendingPathComponent("dsc_calls.json") }

    public init(url: URL = DSCArchive.defaultURL) {
        self.url = url
        if let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([DSCEntry].self, from: data) {
            entries = Array(list.prefix(Self.keep))
        }
    }

    /// What the app shows at start: the newest `shownAtStart`, newest first.
    public var newest: [DSCEntry] { Array(entries.prefix(Self.shownAtStart)) }

    /// The highest call number stored (0: none): new calls are numbered
    /// after it, so numbers (and reply links) stay unique.
    public var maxID: Int { entries.map(\.call.id).max() ?? 0 }

    /// A call received: first in the file.
    public func add(_ e: DSCEntry) {
        entries.removeAll { $0.call.id == e.call.id }
        entries.insert(e, at: 0)
        if entries.count > Self.keep { entries.removeLast(entries.count - Self.keep) }
        save()
    }

    /// A call stored changed (a reply link).
    public func update(_ e: DSCEntry) {
        guard let i = entries.firstIndex(where: { $0.call.id == e.call.id }) else { return }
        entries[i] = e
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
