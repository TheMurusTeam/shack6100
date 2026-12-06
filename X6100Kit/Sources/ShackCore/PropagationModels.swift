import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import X6100Kit
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

// The data of PHONE's band conditions tabs, fetched and kept between
// starts: one model per source, one each for the whole app.

/// KC2G's ionosonde stations (prop.kc2g.com), fetched every 15 minutes and
/// kept for the next start; one for the whole app.
@MainActor
public final class IonosondeModel {
    public static let shared = IonosondeModel()
    public static let changed = Notification.Name("X6100IonosondesChanged")
    public static let interval: TimeInterval = 15 * 60

    public private(set) var stations: [Ionosonde] = []
    public private(set) var error: String?
    public private(set) var fetched: Date?
    private var timer: Timer?
    private var loading = false

    private enum Key {
        static let json = "IonosondesJSON"
        static let date = "IonosondesDate"
    }

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Key.json) {
            stations = Ionosondes.parse(data) ?? []
            fetched = d.object(forKey: Key.date) as? Date
        }
    }

    /// Fetches now if the data is older than the interval, then on it.
    public func start() {
        guard timer == nil else { return }
        if fetched.map({ Date().timeIntervalSince($0) > Self.interval }) ?? true { fetch() }
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fetch() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func fetch() {
        guard !loading else { return }
        loading = true
        var request = URLRequest(url: Ionosondes.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("x6100-mac", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, _, err in
            let parsed = data.flatMap { Ionosondes.parse($0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let m = IonosondeModel.shared
                    m.loading = false
                    if let parsed, let data {
                        m.stations = parsed
                        m.fetched = Date()
                        m.error = nil
                        UserDefaults.standard.set(data, forKey: Key.json)
                        UserDefaults.standard.set(m.fetched, forKey: Key.date)
                    } else {
                        m.error = err?.localizedDescription ?? "No ionosonde data in the answer"
                    }
                    NotificationCenter.default.post(name: Self.changed, object: m)
                }
            }
        }.resume()
    }
}

/// N0NBH's HF band conditions (hamqsl.com), fetched every hour and kept
/// for the next start; one for the whole app.
@MainActor
public final class SolarConditionsModel {
    public static let shared = SolarConditionsModel()
    public static let changed = Notification.Name("X6100SolarConditionsChanged")

    public private(set) var conditions: SolarConditions?
    public private(set) var error: String?
    public private(set) var fetched: Date?
    private var timer: Timer?
    private var loading = false

    private enum Key {
        static let xml = "SolarConditionsXML"
        static let date = "SolarConditionsDate"
    }

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Key.xml) {
            conditions = SolarConditions.parse(data)
            fetched = d.object(forKey: Key.date) as? Date
        }
    }

    /// Fetches now if the data is older than an hour, then every hour.
    public func start() {
        guard timer == nil else { return }
        if fetched.map({ Date().timeIntervalSince($0) > 3600 }) ?? true { fetch() }
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fetch() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func fetch() {
        guard !loading else { return }
        loading = true
        var request = URLRequest(url: SolarConditions.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("x6100-mac", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, _, err in
            let parsed = data.flatMap { SolarConditions.parse($0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let m = SolarConditionsModel.shared
                    m.loading = false
                    if let parsed, let data {
                        m.conditions = parsed
                        m.fetched = Date()
                        m.error = nil
                        UserDefaults.standard.set(data, forKey: Key.xml)
                        UserDefaults.standard.set(m.fetched, forKey: Key.date)
                    } else {
                        m.error = err?.localizedDescription ?? "No band conditions in the answer"
                    }
                    NotificationCenter.default.post(name: Self.changed, object: m)
                }
            }
        }.resume()
    }
}

/// The BoM's global foF2 map, fetched every 15 minutes (the map's own
/// pace) and kept for the next start; one for the whole app.
@MainActor
public final class IonosphereMapModel {
    public static let shared = IonosphereMapModel()
    public static let changed = Notification.Name("X6100IonosphereMapChanged")
    public static let interval: TimeInterval = 15 * 60

    public private(set) var map: IonosphereMap?
    /// When the BoM made it (Last-Modified), or when it was fetched.
    public private(set) var made: Date?
    public private(set) var error: String?
    private var fetched: Date?
    private var timer: Timer?
    private var loading = false

    private enum Key {
        static let gif = "IonosphereMapGIF"
        static let date = "IonosphereMapDate"
        static let made = "IonosphereMapMade"
    }

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Key.gif), let m = Self.decode(data) {
            map = m
            fetched = d.object(forKey: Key.date) as? Date
            made = d.object(forKey: Key.made) as? Date
        }
    }

    public func start() {
        guard timer == nil else { return }
        if fetched.map({ Date().timeIntervalSince($0) > Self.interval }) ?? true { fetch() }
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fetch() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func fetch() {
        guard !loading else { return }
        loading = true
        var request = URLRequest(url: IonosphereMap.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("x6100-mac", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, err in
            let lastModified = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Last-Modified")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let m = IonosphereMapModel.shared
                    m.loading = false
                    if let data, let parsed = Self.decode(data) {
                        m.map = parsed
                        m.fetched = Date()
                        m.made = lastModified.flatMap { Self.httpDate.date(from: $0) } ?? m.fetched
                        m.error = nil
                        let d = UserDefaults.standard
                        d.set(data, forKey: Key.gif)
                        d.set(m.fetched, forKey: Key.date)
                        d.set(m.made, forKey: Key.made)
                    } else {
                        m.error = err?.localizedDescription ?? "No ionospheric map in the answer"
                    }
                    NotificationCenter.default.post(name: Self.changed, object: m)
                }
            }
        }.resume()
    }

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    /// The GIF's pixels in RGB, then the classes. Drawn in the picture's
    /// own colour space, so the colours stay as they are (the classes
    /// allow some difference anyway).
    private static func decode(_ data: Data) -> IonosphereMap? {
        #if canImport(ImageIO)
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return nil }
        let space = cg.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        // Row 0 of the buffer is the top of the picture.
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0 ..< w * h {
            rgb[i * 3] = rgba[i * 4]; rgb[i * 3 + 1] = rgba[i * 4 + 1]; rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return IonosphereMap(rgb: rgb, width: w, height: h)
        #else
        return nil
        #endif
    }
}

/// NOAA SWPC's data (SpaceWeather), fetched every 10 minutes and kept for
/// the next start; one for the whole app.
@MainActor
public final class SpaceWeatherModel {
    public static let shared = SpaceWeatherModel()
    public static let changed = Notification.Name("X6100SpaceWeatherChanged")
    public static let interval: TimeInterval = 10 * 60

    public private(set) var kp: [SpaceWeather.Sample] = []
    public private(set) var xray: [SpaceWeather.Sample] = []
    public private(set) var scales: SpaceWeather.Scales?
    public private(set) var flux: Double?
    public private(set) var windSpeed: Double?
    public private(set) var bz: Double?
    public private(set) var absorption: SpaceWeather.Absorption?
    public private(set) var error: String?
    private var fetched: Date?
    private var timer: Timer?
    private var pending = 0
    private var failure: String?

    private static let urls = [SpaceWeather.kpURL, SpaceWeather.xrayURL, SpaceWeather.scalesURL,
                               SpaceWeather.fluxURL, SpaceWeather.windSpeedURL, SpaceWeather.windFieldURL,
                               SpaceWeather.drapURL]
    private static let dateKey = "SpaceWeatherDate"
    private static func key(_ u: URL) -> String { "SpaceWeather " + u.lastPathComponent }

    private init() {
        let d = UserDefaults.standard
        var all = true
        for u in Self.urls {
            if let data = d.data(forKey: Self.key(u)) { take(data, from: u) } else { all = false }
        }
        // A source not kept yet (one added in a new version): fetch now.
        fetched = all ? d.object(forKey: Self.dateKey) as? Date : nil
    }

    public var hasData: Bool { !kp.isEmpty || !xray.isEmpty || scales != nil }

    public func start() {
        guard timer == nil else { return }
        if fetched.map({ Date().timeIntervalSince($0) > Self.interval }) ?? true { fetch() }
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fetch() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    public func fetch() {
        guard pending == 0 else { return }
        pending = Self.urls.count
        failure = nil
        for u in Self.urls {
            var request = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("x6100-mac", forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: request) { data, response, err in
                let ok = (response as? HTTPURLResponse)?.statusCode == 200
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let m = SpaceWeatherModel.shared
                        if let data, ok, m.take(data, from: u) {
                            UserDefaults.standard.set(data, forKey: Self.key(u))
                        } else {
                            m.failure = err?.localizedDescription ?? "No data from \(u.lastPathComponent)"
                        }
                        m.pending -= 1
                        if m.pending == 0 {
                            m.error = m.failure
                            m.fetched = Date()
                            UserDefaults.standard.set(m.fetched, forKey: Self.dateKey)
                            NotificationCenter.default.post(name: Self.changed, object: m)
                        }
                    }
                }
            }.resume()
        }
    }

    @discardableResult
    private func take(_ data: Data, from u: URL) -> Bool {
        switch u {
        case SpaceWeather.kpURL: if let v = SpaceWeather.parseKp(data), !v.isEmpty { kp = v; return true }
        case SpaceWeather.xrayURL: if let v = SpaceWeather.parseXray(data), !v.isEmpty { xray = v; return true }
        case SpaceWeather.scalesURL: if let v = SpaceWeather.parseScales(data) { scales = v; return true }
        case SpaceWeather.fluxURL: if let v = SpaceWeather.parseSummary(data, key: "flux") { flux = v; return true }
        case SpaceWeather.windSpeedURL: if let v = SpaceWeather.parseSummary(data, key: "proton_speed") { windSpeed = v; return true }
        case SpaceWeather.windFieldURL: if let v = SpaceWeather.parseSummary(data, key: "bz_gsm") { bz = v; return true }
        case SpaceWeather.drapURL: if let v = SpaceWeather.parseAbsorption(data) { absorption = v; return true }
        default: break
        }
        return false
    }
}
