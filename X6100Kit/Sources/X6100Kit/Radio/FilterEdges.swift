/// The receive filter in audio Hz, as the radio's filter panel shows it
/// (cfg.filter.low / cfg.filter.high in the firmware).
///
/// Firmware 1KO125 with the 7E 01 command reports both edges exactly.
/// Other firmware only tells the width (1A 03), so the edges are
/// estimated the way the firmware computes them (settings_manager.cpp,
/// cur_filter_low_compute / cur_filter_high_compute).
public struct FilterEdges: Equatable, Sendable {
    public var low: Int
    public var high: Int
    /// True when read with 7E 01, false when estimated from the width.
    public var isExact: Bool

    public init(low: Int, high: Int, isExact: Bool = true) {
        self.low = low
        self.high = high
        self.isExact = isExact
    }

    public var width: Int { high - low }

    /// Lowest SSB edge of the firmware's default filter (filter_low).
    public static let defaultSSBLow = 50

    /// Estimate from the mode, the width of 1A 03 and the CW pitch (14 09):
    ///   SSB / data: low = 50 Hz (the firmware default; not reported)
    ///   AM / NFM:   low = 0, high = width
    ///   CW:         centred on the pitch, low never below 0
    public static func estimate(mode: OperatingMode?, width: Int?, cwPitch: Int?) -> FilterEdges? {
        guard let mode, let w = width, w > 0 else { return nil }
        switch mode {
        case .lsb, .usb, .lsbData, .usbData:
            return FilterEdges(low: defaultSSBLow, high: defaultSSBLow + w, isExact: false)
        case .am, .nfm:
            return FilterEdges(low: 0, high: w, isExact: false)
        case .cw, .cwr:
            let low = max(0, (cwPitch ?? 600) - w / 2)
            return FilterEdges(low: low, high: low + w, isExact: false)
        }
    }

    /// The radio frequencies the filter lets through with the dial at
    /// `dial`, the way the radio draws it on its spectrum (spectrum.c,
    /// update_filters): lower sideband modes below the dial, AM/NFM on
    /// both sides, the others above.
    ///
    /// CW and CW-R: the dial is the frequency of the signal heard at the
    /// pitch, so the radio moves its markers by the pitch (mode_lo_offset =
    /// ∓ key tone): the filter is drawn around the dial, from low − pitch to
    /// high − pitch (CW-R mirrored). `pitch` nil: the middle of the filter,
    /// which the radio keeps on the pitch in CW.
    public func radioRange(dial: Int, mode: OperatingMode, pitch: Int? = nil) -> ClosedRange<Int> {
        let p = pitch ?? (low + high) / 2
        switch mode {
        case .lsb, .lsbData:
            return (dial - high)...(dial - low)
        case .cwr:
            return (dial - high + p)...(dial - low + p)
        case .am, .nfm:
            return (dial - high)...(dial + high)
        case .usb, .usbData:
            return (dial + low)...(dial + high)
        case .cw:
            return (dial + low - p)...(dial + high - p)
        }
    }
}

/// CW pitch as 14 09 carries it: 0 = 300 Hz, 128 = 600 Hz, 255 = 900 Hz,
/// rounded to 5 Hz like the firmware (ci_cw_pitch_2_x).
public enum CWPitch {
    public static func hertz(civValue v: Int) -> Int {
        let tone = 2.3529411764705883 * Double(min(max(v, 0), 255)) + 300
        return Int((tone / 5).rounded()) * 5
    }
}
