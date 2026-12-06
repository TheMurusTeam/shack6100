import AppKit
import MapKit
import X6100Kit

/// Where your signal is heard: the stations that reported it to PSK
/// Reporter, with a great-circle line from your locator to each.
@MainActor
final class PSKMap: NSObject, MKMapViewDelegate {
    let mapView = MKMapView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let creditLabel = NSTextField(labelWithString: PSKReporter.credit)
    private var home: MKPointAnnotation?
    /// The connection's state, shown under the count.
    var connectionState = "" { didSet { updateStatus() } }
    private var count = 0
    private weak var container: NSView?

    /// Status at the top left, credits at the bottom left (the container
    /// is not flipped: y grows upwards).
    private func layOutLabels() {
        let m = mapView.frame
        statusLabel.sizeToFit()
        creditLabel.sizeToFit()
        statusLabel.setFrameOrigin(NSPoint(x: m.minX + 6, y: m.maxY - 6 - statusLabel.frame.height))
        creditLabel.setFrameOrigin(NSPoint(x: m.minX + 6, y: m.minY + 4))
    }

    /// Builds the map inside `container`, filling it.
    func install(in container: NSView, inset: CGFloat = 4) {
        mapView.frame = container.bounds.insetBy(dx: inset, dy: inset)
        mapView.autoresizingMask = [.width, .height]
        mapView.appearance = NSAppearance(named: .darkAqua)
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        mapView.preferredConfiguration = config
        mapView.showsCompass = false
        mapView.showsZoomControls = true
        mapView.delegate = self
        container.addSubview(mapView)

        // Over the map, but not inside it: MapKit lays out its own
        // subviews, and views added there with constraints crash it.
        for (label, size) in [(statusLabel, 11.0), (creditLabel, 9.0)] {
            label.font = .systemFont(ofSize: size)
            label.textColor = .white
            label.drawsBackground = true
            label.backgroundColor = NSColor(calibratedWhite: 0, alpha: 0.55)
            label.maximumNumberOfLines = 2
            container.addSubview(label, positioned: .above, relativeTo: mapView)
        }
        self.container = container
        layOutLabels()
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: container,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layOutLabels() }
        }
        updateStatus()
    }

    /// The receivers of `spots` (the latest report of each), seen from
    /// `locator`.
    func show(_ spots: [PSKSpot], from locator: String) {
        mapView.removeAnnotations(mapView.annotations)
        mapView.removeOverlays(mapView.overlays)
        home = nil
        var latest: [String: PSKSpot] = [:]
        for s in spots where latest[s.receiverCall].map({ $0.time < s.time }) ?? true {
            latest[s.receiverCall] = s
        }
        let homeCoord = Maidenhead.coordinates(String(locator.prefix(6))).map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
        if let homeCoord {
            let h = MKPointAnnotation()
            h.coordinate = homeCoord
            h.title = "You (\(locator.uppercased()))"
            mapView.addAnnotation(h)
            home = h
        }
        var points: [CLLocationCoordinate2D] = homeCoord.map { [$0] } ?? []
        for s in latest.values.sorted(by: { $0.report < $1.report }) {
            guard let c = Maidenhead.coordinates(String(s.receiverLocator.prefix(6))) else { continue }
            let coord = CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)
            let a = ReceiverAnnotation(spot: s, coordinate: coord, from: locator)
            mapView.addAnnotation(a)
            points.append(coord)
            if let homeCoord {
                // A plain MKGeodesicPolyline (MapKit's factory does not make
                // subclasses): the report goes in its title.
                let line = MKGeodesicPolyline(coordinates: [homeCoord, coord], count: 2)
                line.title = String(s.report)
                mapView.addOverlay(line, level: .aboveRoads)
            }
        }
        count = latest.count
        updateStatus()
        fit(points)
    }

    /// Shows all of `points`, never closer than about 1000 km across
    /// (a few nearby stations would ask for a zoom MapKit refuses). Done
    /// after the current layout pass, once the map has a size.
    private func fit(_ points: [CLLocationCoordinate2D]) {
        guard !points.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.fitNow(points, tries: 5) }
        }
    }

    private func fitNow(_ points: [CLLocationCoordinate2D], tries: Int) {
        let size = mapView.bounds.size
        guard size.width > 120, size.height > 120 else {
            guard tries > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                MainActor.assumeIsolated { self?.fitNow(points, tries: tries - 1) }
            }
            return
        }
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for p in points where CLLocationCoordinate2DIsValid(p) {
            let m = MKMapPoint(p)
            minX = min(minX, m.x); maxX = max(maxX, m.x)
            minY = min(minY, m.y); maxY = max(maxY, m.y)
        }
        guard minX.isFinite, minY.isFinite else { return }
        // 1 km is about 6700 map points at mid latitudes.
        let minSide = 7_000_000.0
        let w = max(maxX - minX, minSide) * 1.25
        let h = max(maxY - minY, minSide) * 1.25
        var rect = MKMapRect(x: (minX + maxX) / 2 - w / 2, y: (minY + maxY) / 2 - h / 2, width: w, height: h)
        rect = rect.intersection(.world)
        guard !rect.isNull, !rect.isEmpty, rect.size.width.isFinite, rect.size.height.isFinite else { return }
        mapView.setVisibleMapRect(rect, animated: false)
    }

    private func updateStatus() {
        let heard = count == 0 ? "Not heard yet" : "Heard by \(count) station\(count == 1 ? "" : "s")"
        statusLabel.stringValue = " \(heard) · last 30 min" + (connectionState.isEmpty ? "" : "\n \(connectionState)") + " "
        layOutLabels()
    }

    /// Colours by the report, as the list's: strong green, weak orange.
    static func color(report: Int) -> NSColor {
        switch report {
        case 0...: return NSColor(srgbRed: 0.2, green: 0.9, blue: 0.2, alpha: 1)
        case -10 ..< 0: return NSColor(srgbRed: 0.95, green: 0.9, blue: 0.2, alpha: 1)
        case -18 ..< -10: return NSColor(srgbRed: 1, green: 0.6, blue: 0.1, alpha: 1)
        default: return NSColor(srgbRed: 1, green: 0.3, blue: 0.25, alpha: 1)
        }
    }

    // MARK: MKMapViewDelegate

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        let isHome = annotation === home
        let id = isHome ? "home" : "rx"
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: id)
            ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
        v.annotation = annotation
        v.canShowCallout = true
        if isHome {
            v.image = Self.dot(color: .white, size: 12, ring: .black)
        } else if let a = annotation as? ReceiverAnnotation {
            v.image = Self.dot(color: Self.color(report: a.spot.report), size: 9, ring: .black)
        }
        // Right-click on a receiver: its call on QRZ.COM.
        if !isHome, let a = annotation as? ReceiverAnnotation, let call = Callsign.base(a.spot.receiverCall) {
            let m = NSMenu()
            m.addItem(QRZ.menuItem(for: call))
            v.menu = m
        } else {
            v.menu = nil
        }
        return v
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        let r = MKPolylineRenderer(overlay: overlay)
        var report = 0
        if let shape = overlay as? MKShape, let t = shape.title, let r = Int(t) { report = r }
        r.strokeColor = Self.color(report: report).withAlphaComponent(0.55)
        r.lineWidth = 1.2
        return r
    }

    private static func dot(color: NSColor, size: CGFloat, ring: NSColor) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let p = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
            color.setFill()
            p.fill()
            ring.setStroke()
            p.lineWidth = 1.5
            p.stroke()
            return true
        }
    }
}

/// A station that heard you.
final class ReceiverAnnotation: NSObject, MKAnnotation {
    let spot: PSKSpot
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?

    init(spot: PSKSpot, coordinate: CLLocationCoordinate2D, from locator: String) {
        self.spot = spot
        self.coordinate = coordinate
        title = "\(spot.receiverCall)  \(spot.report > 0 ? "+" : "")\(spot.report) dB"
        var parts = [String(spot.receiverLocator.prefix(6))]
        if let km = Maidenhead.distanceKm(locator, String(spot.receiverLocator.prefix(6))) { parts.append("\(km) km") }
        parts.append(Self.utc.string(from: Date(timeIntervalSince1970: spot.time)) + " UTC")
        subtitle = parts.joined(separator: " · ")
    }

    private static let utc: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "HH:mm"
        return f
    }()
}
