// Rules for changing the RX filter from the app, per mode group, as the
// firmware allows them (settings_manager.cpp): SSB and data modes have
// two free edges; AM/NFM keep the low edge at 0 and only the width
// changes; CW stays centred on the pitch and only the width changes.

/// The firmware keeps a separate filter for each of these.
public enum FilterGroup: Sendable, Equatable {
    case ssb, data, cw, am

    public init(_ mode: OperatingMode) {
        switch mode {
        case .lsb, .usb: self = .ssb
        case .lsbData, .usbData: self = .data
        case .cw, .cwr: self = .cw
        case .am, .nfm: self = .am
        }
    }

    /// True when low and high can be set separately; otherwise only the
    /// width.
    public var hasTwoEdges: Bool { self == .ssb || self == .data }

    /// Step of the controls, Hz.
    public var step: Int {
        switch self {
        case .ssb, .data: return 50
        case .cw: return 10
        case .am: return 100
        }
    }

    /// Allowed width (the firmware caps the high edge at 6000 Hz).
    public var widthRange: ClosedRange<Int> {
        switch self {
        case .ssb, .data: return 100...6000
        case .cw: return 50...3000
        case .am: return 1000...6000
        }
    }

    public var presets: [FilterPreset] {
        switch self {
        case .ssb:
            return [FilterPreset(low: 300, high: 2100), FilterPreset(low: 300, high: 2700), FilterPreset(low: 100, high: 3100)]
        case .data:
            return [FilterPreset(low: 1250, high: 1750), FilterPreset(low: 300, high: 2700), FilterPreset(low: 100, high: 3100)]
        case .cw:
            return [FilterPreset(width: 250), FilterPreset(width: 500), FilterPreset(width: 1200)]
        case .am:
            return [FilterPreset(width: 3000), FilterPreset(width: 4000), FilterPreset(width: 5000)]
        }
    }

    /// Edges for a width-only group (CW, AM/NFM), in the form the radio
    /// takes them on 7E 01 so that it ends up with exactly this width.
    /// CW: centred on the pitch; when that would go below 0 the filter
    /// starts at 0 (as the firmware does). AM: 0…width.
    public func edges(width: Int, cwPitch: Int?) -> FilterEdges {
        let w = min(max(width, widthRange.lowerBound), widthRange.upperBound)
        switch self {
        case .cw:
            let pitch = cwPitch ?? 600
            if pitch - w / 2 >= 0 { return FilterEdges(low: pitch - w / 2, high: pitch - w / 2 + w) }
            return FilterEdges(low: 0, high: w)
        default:
            return FilterEdges(low: 0, high: w)
        }
    }

    /// Two-edge groups: keeps low in 0…high−100 and high in low+100…6000,
    /// moving `low` (or `high`, when `keepingLow`) to make room.
    public func clamp(low: Int, high: Int, keepingLow: Bool = false) -> FilterEdges {
        let minWidth = widthRange.lowerBound, top = 6000
        var lo = min(max(low, 0), top - minWidth)
        var hi = min(max(high, minWidth), top)
        if hi - lo < minWidth {
            if keepingLow { hi = min(lo + minWidth, top); lo = hi - minWidth } else { lo = max(hi - minWidth, 0); hi = lo + minWidth }
        }
        return FilterEdges(low: lo, high: hi)
    }
}

/// One entry of the preset menu.
public struct FilterPreset: Equatable, Sendable {
    /// Fixed edges (SSB, data) or nil for width-only groups.
    public var low: Int?
    public var high: Int?
    public var width: Int

    public init(low: Int, high: Int) {
        self.low = low
        self.high = high
        width = high - low
    }

    public init(width: Int) {
        self.width = width
    }

    /// "2.4k", "3.0k", "500"
    public var title: String {
        if width < 1000 { return "\(width)" }
        let tenths = (width + 50) / 100
        return "\(tenths / 10).\(tenths % 10)k"
    }

    public func edges(in group: FilterGroup, cwPitch: Int?) -> FilterEdges {
        if let low, let high { return FilterEdges(low: low, high: high) }
        return group.edges(width: width, cwPitch: cwPitch)
    }

    /// True when the radio's filter is this preset.
    public func matches(_ e: FilterEdges, in group: FilterGroup) -> Bool {
        if let low, let high { return e.low == low && e.high == high }
        return e.width == width
    }
}
