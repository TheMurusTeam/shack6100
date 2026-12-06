import Foundation

/// Where the app keeps the pictures it saves (SSTV, WEFAX).
public enum StorageFolders {
    /// Mac: ~/Pictures/X6100. iPad: the app's Documents folder, shown in
    /// the Files app ("On My iPad › Shack 6100").
    public static var pictures: URL {
        #if os(iOS)
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
        #else
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return pictures.appendingPathComponent("X6100", isDirectory: true)
        #endif
    }

    /// Where the logs are kept (the FT8 log). Mac: the app's Application
    /// Support folder (X6100). iPad: Documents/Logs, shown in the Files app.
    public static var logs: URL {
        #if os(iOS)
        return pictures.appendingPathComponent("Logs", isDirectory: true)
        #else
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return support.appendingPathComponent("X6100", isDirectory: true)
        #endif
    }
}
