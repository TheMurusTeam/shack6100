import UIKit
import MapKit
import X6100Kit

/// Where your signal is heard, as the Mac's PSKMap: the stations that
/// reported it to PSK Reporter, with a great-circle line from your locator
/// to each.
@MainActor
final class PSKMap: NSObject, MKMapViewDelegate {
    let mapView = MKMapView()
    private let statusLabel = PaddedLabel()
    private let creditLabel = PaddedLabel()
    private var home: MKPointAnnotation?
    /// The connection's state, shown under the count.
    var connectionState = "" { didSet { updateStatus() } }
    private var count = 0
    private weak var container: UIView?
    private var inset: CGFloat = 4

    /// Builds the map inside `container`, filling it.
    func install(in container: UIView, inset: CGFloat = 4) {
        self.inset = inset
        mapView.frame = container.bounds.insetBy(dx: inset, dy: inset)
        mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mapView.overrideUserInterfaceStyle = .dark
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        mapView.preferredConfiguration = config
        mapView.showsCompass = false
        mapView.layer.cornerRadius = 4
        mapView.clipsToBounds = true
        mapView.delegate = self
        container.addSubview(mapView)

        // Over the map, but not inside it: MapKit lays out its own subviews.
        creditLabel.text = PSKReporter.credit
        for (label, size) in [(statusLabel, 12.0), (creditLabel, 10.0)] {
            label.font = .systemFont(ofSize: size)
            label.textColor = .white
            label.backgroundColor = UIColor(white: 0, alpha: 0.55)
            label.numberOfLines = 2
            label.isUserInteractionEnabled = false
            container.addSubview(label)
        }
        self.container = container
        updateStatus()
    }

    /// Status at the top left, credits at the bottom left; call from the
    /// container's controller when it lays out.
    func layOutLabels() {
        let m = mapView.frame
        let maxW = max(m.width - 12, 40)
        statusLabel.frame.size = statusLabel.sizeThatFits(CGSize(width: maxW, height: 100))
        creditLabel.frame.size = creditLabel.sizeThatFits(CGSize(width: maxW, height: 100))
        statusLabel.frame.origin = CGPoint(x: m.minX + 6, y: m.minY + 6)
        creditLabel.frame.origin = CGPoint(x: m.minX + 6, y: m.maxY - 4 - creditLabel.frame.height)
    }

    /// The user has moved or zoomed the map: it is not fitted to the
    /// stations again until `resetView()` (another band, mode or locator).
    private var userMoved = false
    /// A finger is on the map: changes wait until it lets go (changing the
    /// map under a gesture can leave MapKit's touch handling stuck).
    private var interacting = false
    private var pending: (spots: [PSKSpot], locator: String)?
    /// What is on the map, by receiver.
    private var shownReceivers: [String: (key: String, annotation: ReceiverAnnotation, line: MKGeodesicPolyline?)] = [:]
    private var homeLocator = ""

    /// Fit the map to the stations again.
    func resetView() {
        userMoved = false
    }

    /// The receivers of `spots` (the latest report of each), seen from
    /// `locator`. Only what changed is replaced.
    func show(_ spots: [PSKSpot], from locator: String) {
        if interacting {
            pending = (spots, locator)
            return
        }
        pending = nil
        var latest: [String: PSKSpot] = [:]
        for s in spots where latest[s.receiverCall].map({ $0.time < s.time }) ?? true {
            latest[s.receiverCall] = s
        }
        let homeCoord = Maidenhead.coordinates(String(locator.prefix(6))).map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
        // Another home: everything again.
        if locator != homeLocator {
            homeLocator = locator
            if let home { mapView.removeAnnotation(home) }
            home = nil
            for r in shownReceivers.values {
                mapView.removeAnnotation(r.annotation)
                if let l = r.line { mapView.removeOverlay(l) }
            }
            shownReceivers = [:]
            if let homeCoord {
                let h = MKPointAnnotation()
                h.coordinate = homeCoord
                h.title = "You (\(locator.uppercased()))"
                mapView.addAnnotation(h)
                home = h
            }
        }
        // Gone or changed receivers out, new ones in.
        for (call, r) in shownReceivers {
            let s = latest[call]
            if s.map({ Self.key($0) }) != r.key {
                mapView.removeAnnotation(r.annotation)
                if let l = r.line { mapView.removeOverlay(l) }
                shownReceivers[call] = nil
            }
        }
        var points: [CLLocationCoordinate2D] = homeCoord.map { [$0] } ?? []
        for s in latest.values.sorted(by: { $0.report < $1.report }) {
            guard let c = Maidenhead.coordinates(String(s.receiverLocator.prefix(6))) else { continue }
            let coord = CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)
            points.append(coord)
            guard shownReceivers[s.receiverCall] == nil else { continue }
            let a = ReceiverAnnotation(spot: s, coordinate: coord, from: locator)
            mapView.addAnnotation(a)
            var line: MKGeodesicPolyline?
            if let homeCoord {
                // A plain MKGeodesicPolyline: the report goes in its title.
                let l = MKGeodesicPolyline(coordinates: [homeCoord, coord], count: 2)
                l.title = String(s.report)
                mapView.addOverlay(l, level: .aboveRoads)
                line = l
            }
            shownReceivers[s.receiverCall] = (Self.key(s), a, line)
        }
        count = latest.count
        updateStatus()
        if !userMoved { fit(points) }
    }

    private static func key(_ s: PSKSpot) -> String {
        "\(s.receiverLocator) \(s.report) \(s.time)"
    }

    /// Whether the map is moving under a finger (MapKit's own gestures).
    private var userIsTouching: Bool {
        let recognizers = mapView.subviews.first?.gestureRecognizers ?? []
        return recognizers.contains { $0.state == .began || $0.state == .changed }
    }

    func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
        if userIsTouching {
            userMoved = true
            interacting = true
        }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        guard interacting else { return }
        interacting = false
        if let p = pending { show(p.spots, from: p.locator) }
    }

    /// Shows all of `points`, never closer than about 1000 km across.
    /// Done after the current layout pass, once the map has a size.
    private func fit(_ points: [CLLocationCoordinate2D]) {
        guard !points.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.fitNow(points, tries: 5) }
        }
    }

    private func fitNow(_ points: [CLLocationCoordinate2D], tries: Int) {
        guard !userMoved, !interacting else { return }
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
        statusLabel.text = "\(heard) · last 30 min" + (connectionState.isEmpty ? "" : "\n\(connectionState)")
        layOutLabels()
    }

    /// Colours by the report, as the list's: strong green, weak orange.
    static func color(report: Int) -> UIColor {
        switch report {
        case 0...: return UIColor(red: 0.2, green: 0.9, blue: 0.2, alpha: 1)
        case -10 ..< 0: return UIColor(red: 0.95, green: 0.9, blue: 0.2, alpha: 1)
        case -18 ..< -10: return UIColor(red: 1, green: 0.6, blue: 0.1, alpha: 1)
        default: return UIColor(red: 1, green: 0.3, blue: 0.25, alpha: 1)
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
            v.image = Self.dot(color: .white, size: 14, ring: .black)
        } else if let a = annotation as? ReceiverAnnotation {
            v.image = Self.dot(color: Self.color(report: a.spot.report), size: 11, ring: .black)
        }
        return v
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        let r = MKPolylineRenderer(overlay: overlay)
        var report = 0
        if let shape = overlay as? MKShape, let t = shape.title, let n = Int(t) { report = n }
        r.strokeColor = Self.color(report: report).withAlphaComponent(0.55)
        r.lineWidth = 1.2
        return r
    }

    private static func dot(color: UIColor, size: CGFloat, ring: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
            let p = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: 0.75, dy: 0.75))
            color.setFill()
            p.fill()
            ring.setStroke()
            p.lineWidth = 1.5
            p.stroke()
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

/// A label with a little room around its text.
final class PaddedLabel: UILabel {
    var padding = UIEdgeInsets(top: 2, left: 5, bottom: 2, right: 5)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: padding))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let inner = super.sizeThatFits(CGSize(width: size.width - padding.left - padding.right, height: size.height))
        return CGSize(width: inner.width + padding.left + padding.right, height: inner.height + padding.top + padding.bottom)
    }
}
