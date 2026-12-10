import SwiftUI
import CoreGraphics

/// The iPhone's FT8 waterfall on the Watch (ContentView's second page; the
/// iPhone streams it only while the page shows):
///   - the newest rows on top, about 16 s; the TX marker red (as wide as
///     the signal), the DX station's frequency green;
///   - under it two buttons: Zoom (1× 2× 4×) and Hold freq.;
///   - the Digital Crown moves the TX marker 40 / zoom Hz a click (40, 20,
///     10); a tap puts it there. Zoomed in, the view follows the marker
///     near the edges. The new frequency goes to the iPhone a moment after
///     the last click.
/// The RF power is on the options page (OptionsPage).
struct WaterfallPage: View {
    @ObservedObject var model: WatchModel

    private static let zooms = [1, 2, 4]
    @State private var zoomIndex = 0
    /// The left edge of the view (Hz).
    @State private var viewLo = 200.0

    /// The Crown, counted in clicks (not a frequency), on a small wheel
    /// that wraps: watchOS makes one notch per click of the range, so a
    /// huge range costs memory (it crashed).
    private static let crownRange = 100
    @State private var crown = 0.0
    @State private var crownClicks = 0

    /// What the Crown and taps set; the iPhone's values win again a moment
    /// after the last local change.
    @State private var txHz = 1500
    @State private var localTXUntil = Date.distantPast
    @State private var txSend: Task<Void, Never>?

    @FocusState private var crownFocused: Bool

    private var w: WatchModel.Waterfall { model.waterfall }
    private var zoom: Int { Self.zooms[zoomIndex] }
    private var span: Double { Double(w.hi - w.lo) / Double(zoom) }
    /// TX Hz per Crown click.
    private var txStep: Int { 40 / zoom }

    var body: some View {
        VStack(spacing: 4) {
            waterfall
                .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 4) {
                pill("\(zoom)×", filled: nil) {
                    zoomIndex = (zoomIndex + 1) % Self.zooms.count
                    follow()
                }
                pill("Hold", icon: w.hold ? "lock.fill" : nil,
                     filled: w.hold ? .blue : nil) {
                    model.setHoldFreq(!w.hold)
                }
            }
            .frame(height: 40)
        }
        .focusable()
        .focused($crownFocused)
        .digitalCrownRotation($crown, from: 0, through: Double(Self.crownRange), by: 1,
                              sensitivity: .medium, isContinuous: true, isHapticFeedbackEnabled: true)
        .onAppear {
            txHz = w.tx
            follow()
            crownFocused = true
        }
        .onChange(of: model.waterfall) { _, new in fromIPhone(new) }
        .onChange(of: crown) { _, value in crownMoved(value) }
    }

    /// A small button: outlined grey, or filled with a colour when on.
    private func pill(_ title: String, icon: String? = nil, filled: Color?,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 2) {
                if let icon { Image(systemName: icon).font(.system(size: 13)) }
                Text(title).lineLimit(1).minimumScaleFactor(0.7)
            }
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(filled == nil ? Color.secondary : Color.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if let filled {
                    Capsule().fill(filled)
                } else {
                    Capsule().stroke(Color.gray, lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: The picture

    private var waterfall: some View {
        GeometryReader { g in
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                guard let image = Self.image(of: w) else { return }
                let x = { (hz: Double) in (hz - viewLo) / span * size.width }
                // Each row its own height (the page holds waterfallRows):
                // new rows push the old ones down, nothing is stretched.
                let rowH = size.height / CGFloat(WatchModel.waterfallRows)
                let full = CGRect(x: x(Double(w.lo)), y: 0, width: x(Double(w.hi)) - x(Double(w.lo)),
                                  height: rowH * CGFloat(w.rows))
                context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: full)
                // The DX station.
                if let rx = w.rx {
                    context.fill(Path(CGRect(x: x(Double(rx)), y: 0, width: 1.5, height: size.height)),
                                 with: .color(.green))
                }
                // TX: as wide as the signal, its frequency on top.
                let a = x(Double(txHz)), b = x(Double(txHz + w.sig))
                context.stroke(Path(CGRect(x: a, y: 0.5, width: max(b - a, 2), height: size.height - 1)),
                               with: .color(.red), lineWidth: 1.5)
                context.draw(Text("\(txHz)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.white),
                             at: CGPoint(x: min(max(a, 16), size.width - 16), y: 7))
            }
            .overlay {
                if w.rows == 0 {
                    Text("Waiting for the iPhone…").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in tapped(at: tap.location.x, width: g.size.width) })
        }
    }

    /// A tap: the TX marker there.
    private func tapped(at x: CGFloat, width: CGFloat) {
        crownFocused = true
        let hz = viewLo + Double(x / max(width, 1)) * span
        setTX(Int((hz / Double(txStep)).rounded()) * txStep)
    }

    /// The rows as a picture, newest on top.
    private static func image(of w: WatchModel.Waterfall) -> CGImage? {
        let rows = w.rows, cols = w.cols
        guard rows > 0, cols > 0 else { return nil }
        var rgba = [UInt8](repeating: 255, count: rows * cols * 4)
        for r in 0..<rows {
            let src = (rows - 1 - r) * cols      // newest first
            for c in 0..<cols {
                let (red, green, blue) = palette[Int(w.bytes[src + c])]
                let i = (r * cols + c) * 4
                rgba[i] = red; rgba[i + 1] = green; rgba[i + 2] = blue
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: cols, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: cols * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Black → blue → yellow → red.
    private static let palette: [(UInt8, UInt8, UInt8)] = (0..<256).map { i in
        let v = Double(i) / 255
        func c(_ x: Double) -> UInt8 { UInt8(max(0, min(255, (x * 255).rounded()))) }
        switch v {
        case ..<0.33:
            return (0, 0, c(0.6 * v / 0.33))
        case ..<0.66:
            let t = (v - 0.33) / 0.33
            return (c(t), c(t), c(0.6 * (1 - t)))
        default:
            let t = (v - 0.66) / 0.34
            return (255, c(1 - t), 0)
        }
    }

    // MARK: The Crown

    /// Whole clicks since the last time: the TX marker moves.
    private func crownMoved(_ value: Double) {
        let clicks = Int(value.rounded())
        var d = clicks - crownClicks
        guard d != 0 else { return }
        crownClicks = clicks
        // Across the wheel's wrap (100 → 0 or 0 → 100): the short way.
        let n = Self.crownRange
        if d > n / 2 { d -= n } else if d < -n / 2 { d += n }
        let aligned = Int((Double(txHz) / Double(txStep)).rounded()) * txStep
        setTX(aligned + d * txStep)
    }

    private func setTX(_ hz: Int) {
        let hz = min(max(hz, w.lo), w.hi - w.sig)
        guard hz != txHz else { return }
        txHz = hz
        follow()
        localTXUntil = Date().addingTimeInterval(1.5)
        txSend?.cancel()
        txSend = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            model.setTXHz(hz)
        }
    }

    // MARK: Following the iPhone

    private func fromIPhone(_ new: WatchModel.Waterfall) {
        if Date() > localTXUntil, new.tx != txHz {
            txHz = new.tx
            follow()
        }
    }

    /// Zoomed in: the view keeps the TX marker inside, a margin from the edges.
    private func follow() {
        let lo = Double(w.lo), hi = Double(w.hi)
        guard zoom > 1 else { viewLo = lo; return }
        let margin = span * 0.15
        let a = Double(txHz), b = Double(txHz + w.sig)
        var v = viewLo
        if a < v + margin { v = a - margin }
        if b > v + span - margin { v = b - span + margin }
        viewLo = min(max(v, lo), hi - span)
    }
}
