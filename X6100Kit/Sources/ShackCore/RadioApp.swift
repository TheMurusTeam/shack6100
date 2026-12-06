import Foundation

/// The "apps" of the radio. Each one decides what the context panel shows.
public enum RadioApp: Int, CaseIterable {
    case voice, cw, rtty, ft8, sstv, wefax, navtex, dsc

    public var title: String {
        switch self {
        case .voice: return "PHONE"
        case .cw: return "CW"
        case .ft8: return "FT8/4/2"
        case .wefax: return "WEFAX"
        case .sstv: return "SSTV"
        case .navtex: return "NAVTEX"
        case .dsc: return "DSC"
        case .rtty: return "RTTY"
        }
    }

    /// The ones that exist so far.
    public var isAvailable: Bool { self == .voice || self == .cw || self == .rtty || self == .ft8 || self == .dsc || self == .wefax || self == .sstv
        || self == .navtex }

    /// Digital apps get a short scope and a tall context panel; PHONE and
    /// CW the tall scope (and their own filter: not locked).
    public var isDigital: Bool { self != .voice && self != .cw }

    /// PHONE: the broadcast strip above the scope.
    public var hasBroadcastBar: Bool { self == .voice }

    /// Apps that work on fixed dial frequencies (FT8/FT4/FT2, DSC): the
    /// radio bar locks tuning too.
    public var isFixedFrequency: Bool { self == .ft8 || self == .dsc }

    /// DSC: the scope only on the left half, the calls on the right from
    /// the top (the context panel takes the whole area under the scope's
    /// top, and the scope sits over its top left corner).
    public var hasNarrowScope: Bool { self == .dsc || self == .sstv || self == .navtex }
}
