import Foundation
import X6100Kit
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

/// Where SSTV pictures live: received ones in SSTV under
/// `StorageFolders.pictures` (~/Pictures/X6100/SSTV on the Mac; PNG, saved
/// as they come in), pictures for transmitting in …/SSTV/TX (the radio's
/// four default pictures are put there the first time).
public enum SSTVStorage {
    public static let changed = Notification.Name("X6100SSTVPicturesChanged")

    public static var receivedFolder: URL {
        StorageFolders.pictures.appendingPathComponent("SSTV", isDirectory: true)
    }

    public static var txFolder: URL { receivedFolder.appendingPathComponent("TX", isDirectory: true) }

    /// Pictures the garbage model called garbage ("Discard garbage" on), as
    /// the radio's sstv/garbage. Not in the browser.
    public static var garbageFolder: URL { receivedFolder.appendingPathComponent("Garbage", isDirectory: true) }

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "bmp"]

    /// A picture dragged in from anywhere, kept where the app can always
    /// read it: in the sandbox the access to a dropped file ends with the
    /// app, and the TX composition and macros keep its path. A picture
    /// already in ~/Pictures/X6100/SSTV stays where it is; any other is
    /// copied into the TX folder (and so shows in the TX strip).
    /// A picture of the TX folder (not a received one).
    public static func isTXPicture(_ url: URL) -> Bool {
        let tx = txFolder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(tx)
    }

    public static func keep(_ url: URL) -> URL {
        let real = url.resolvingSymlinksInPath().standardizedFileURL
        let ours = receivedFolder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        if real.path.hasPrefix(ours) { return url }
        let fm = FileManager.default
        try? fm.createDirectory(at: txFolder, withIntermediateDirectories: true)
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var dest = txFolder.appendingPathComponent(url.lastPathComponent)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            // The same picture dropped again: use the copy already there.
            if fm.contentsEqual(atPath: dest.path, andPath: url.path) { return dest }
            dest = txFolder.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        do {
            try fm.copyItem(at: url, to: dest)
            NotificationCenter.default.post(name: changed, object: nil)
            return dest
        } catch {
            return url
        }
    }

    /// Pictures of a folder, newest first. A picture with its ML-denoised
    /// copy (NAME.png and NAME_dn.png): the copy only.
    public static func pictures(in folder: URL, limit: Int = 200) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles])) ?? []
        let names = Set(urls.map(\.lastPathComponent))
        let dated = urls.filter { url in
            guard imageExtensions.contains(url.pathExtension.lowercased()) else { return false }
            let base = url.deletingPathExtension().lastPathComponent
            return !names.contains(base + "_dn." + url.pathExtension)
        }.map { url in
            (url, (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast)
        }
        return dated.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// The TX folder, with the radio's default pictures the first time.
    public static func prepareTXFolder() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: txFolder.path) else { return }
        try? fm.createDirectory(at: txFolder, withIntermediateDirectories: true)
        for i in 1 ... 4 {
            if let src = Bundle.main.url(forResource: "sstv_defaultpic\(i)", withExtension: "png") {
                try? fm.copyItem(at: src, to: txFolder.appendingPathComponent("defaultpic\(i).png"))
            }
        }
    }

    /// Copies pictures (dropped from the Finder) into the TX folder.
    public static func addToTX(_ urls: [URL]) {
        prepareTXFolder()
        for url in urls where imageExtensions.contains(url.pathExtension.lowercased()) {
            var dest = txFolder.appendingPathComponent(url.lastPathComponent)
            var n = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                dest = txFolder.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) \(n).\(url.pathExtension)")
                n += 1
            }
            try? FileManager.default.copyItem(at: url, to: dest)
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    #if canImport(ImageIO)
    public static func cgImage(_ image: SSTVImage) -> CGImage? {
        cgImage(rgb: image.rgb, width: image.width, height: image.height)
    }

    public static func cgImage(rgb: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, rgb.count >= width * height * 3,
              let provider = CGDataProvider(data: Data(rgb) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: width * 3,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A received picture as PNG, named as on the radio plus the mode:
    /// sstv-YYYYMMDD-HHMMSS-Robot36.png (UTC), in the Garbage folder if it is
    /// garbage. Always the picture as decoded; denoised by ML, also that one
    /// as NAME_dn.png, as on the radio (a classic denoise is not saved).
    /// Off the main thread; the result on the main thread: the name of the
    /// file that has the picture shown (NAME_dn.png when there is one), or
    /// nil.
    public static func save(_ image: SSTVImage, completion: @escaping @Sendable (String?) -> Void) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let base = "sstv-\(f.string(from: image.time))-\(image.mode.name.replacingOccurrences(of: " ", with: ""))"
        let folder = image.isGarbage ? garbageFolder : receivedFolder
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let ok = write(image.original ?? image.rgb, image, to: folder.appendingPathComponent(base + ".png"))
            var shown: String? = ok ? base + ".png" : nil
            if ok, image.denoisedBy == .ml, write(image.rgb, image, to: folder.appendingPathComponent(base + "_dn.png")) {
                shown = base + "_dn.png"
            }
            let result = shown
            DispatchQueue.main.async {
                if ok { NotificationCenter.default.post(name: changed, object: nil) }
                completion(result)
            }
        }
    }

    private static func write(_ rgb: [UInt8], _ image: SSTVImage, to url: URL) -> Bool {
        guard let cg = cgImage(rgb: rgb, width: image.width, height: image.height),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(dest, cg, nil)
        return CGImageDestinationFinalize(dest)
    }
    #endif
}

/// A picture on the RX canvas: the rows drawn as they come, then the final
/// decode.
public final class SSTVPicture {
    public let id: Int
    public var mode: SSTVMode
    public private(set) var width: Int
    public private(set) var height: Int
    public private(set) var rgb: [UInt8]
    public private(set) var rowsDrawn = 0
    public var isFinal = false
    /// The quality bars (as the radio's Auto RX), measured as rows come in.
    public private(set) var quality: SSTVQuality
    /// Shown while the picture comes in in Auto RX (off from its decode on).
    public var showsQuality = false
    /// The PNG it was saved as (it can then be dragged to the TX canvas).
    public var savedURL: URL?

    public init(id: Int, mode: SSTVMode) {
        self.id = id
        self.mode = mode
        width = mode.width
        height = mode.height
        rgb = [UInt8](repeating: 0, count: width * height * 3)
        quality = SSTVQuality(width: width, height: height)
    }

    /// A picture already decoded (or opened).
    public init(image: SSTVImage, id: Int = 0) {
        self.id = id
        mode = image.mode
        width = image.width
        height = image.height
        rgb = image.rgb
        rowsDrawn = image.height
        isFinal = true
        quality = SSTVQuality(width: image.width, height: image.height)
    }

    public func add(_ rows: [SSTVRow]) {
        for r in rows where r.index >= 0 && r.index < height {
            let w = min(r.rgb.count / 3, width)
            let base = r.index * width * 3
            rgb.replaceSubrange(base ..< base + w * 3, with: r.rgb[0 ..< w * 3])
            rowsDrawn = max(rowsDrawn, r.index + 1)
        }
        if showsQuality { quality.update(rgb: rgb, rowsDrawn: rowsDrawn) }
    }

    public func finish(_ image: SSTVImage) {
        mode = image.mode
        width = image.width
        height = image.height
        rgb = image.rgb
        rowsDrawn = height
        isFinal = true
        showsQuality = false
    }

    #if canImport(ImageIO)
    public var cgImage: CGImage? { SSTVStorage.cgImage(rgb: rgb, width: width, height: height) }
    #endif
    public var progress: Double { height > 0 ? Double(rowsDrawn) / Double(height) : 0 }
}
