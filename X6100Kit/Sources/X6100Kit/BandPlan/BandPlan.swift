// Band plan shown between the spectrum and the waterfall.
//
// Sources:
//   - IARU Region 1 HF band plan, effective 16 October 2020 (Novi Sad),
//     revised 2021: segments, maximum bandwidths, centres of activity.
//   - IARU Region 1 VHF band plan, 50 MHz section (VHF Managers Handbook).
//   - ITU broadcasting bands for Region 1 (LF/MF, tropical HF, and the
//     HF bands of RR Article 12).
//   - CB: the 40 CEPT channels, 26.965-27.405 MHz (as in Italy).
//
// A band plan is a recommendation, not a licence: national rules (60 m,
// 6 m above all) come first.

public struct BandSegment: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case cw, digital, unattended, beacon, allModes, fm, satellite, broadcast, cb

        /// What fits in the stripe.
        public var shortLabel: String {
            switch self {
            case .cw: return "CW"
            case .digital: return "DIGI"
            case .unattended: return "DIGI UN."
            case .beacon: return "BCN"
            case .allModes: return "ALL"
            case .fm: return "FM"
            case .satellite: return "SAT"
            case .broadcast: return "BC"
            case .cb: return "CB"
            }
        }

        public var name: String {
            switch self {
            case .cw: return "CW"
            case .digital: return "Digimodes"
            case .unattended: return "Unattended digimodes"
            case .beacon: return "Beacons"
            case .allModes: return "All modes"
            case .fm: return "FM"
            case .satellite: return "Satellite"
            case .broadcast: return "Broadcast"
            case .cb: return "CB"
            }
        }
    }

    /// Hz
    public let lower: Int
    public let upper: Int
    public let kind: Kind
    /// "40m", "41m BC", "CB"…
    public let band: String
    /// From the band plan's usage column, "" when it adds nothing.
    public let detail: String
    /// Hz, nil when the plan gives none.
    public let maxBandwidth: Int?

    public var width: Int { upper - lower }
}

/// A single frequency of the plan: centre of activity, calling channel,
/// CB channel.
public struct BandMarker: Equatable, Sendable {
    public let frequency: Int
    public let label: String
}

public struct BandPlan: Sendable {
    public let name: String
    /// Sorted, not overlapping.
    public let segments: [BandSegment]
    /// Sorted.
    public let markers: [BandMarker]

    public func segments(from lower: Int, to upper: Int) -> [BandSegment] {
        segments.filter { $0.upper > lower && $0.lower < upper }
    }

    public func segment(at hz: Int) -> BandSegment? {
        segments.first { hz >= $0.lower && hz < $0.upper }
    }

    public func markers(from lower: Int, to upper: Int) -> [BandMarker] {
        markers.filter { $0.frequency >= lower && $0.frequency <= upper }
    }
}

// MARK: - Region 1

extension BandPlan {
    public static let region1 = BandPlan(
        name: "IARU Region 1",
        segments: (Region1.amateur + Region1.broadcast + Region1.cb).sorted { $0.lower < $1.lower },
        markers: (Region1.centres + Region1.cbChannels).sorted { $0.frequency < $1.frequency }
    )
}

private enum Region1 {
    /// kHz (Double for 60 m's half kHz) to Hz.
    static func k(_ v: Double) -> Int { Int((v * 1000).rounded()) }

    static func s(_ lo: Double, _ hi: Double, _ kind: BandSegment.Kind, _ band: String,
                  _ bw: Int?, _ detail: String = "") -> BandSegment {
        BandSegment(lower: k(lo), upper: k(hi), kind: kind, band: band, detail: detail, maxBandwidth: bw)
    }

    static func m(_ f: Double, _ label: String) -> BandMarker {
        BandMarker(frequency: k(f), label: label)
    }

    static let amateur: [BandSegment] = [
        // 160 m
        s(1810, 1838, .cw, "160m", 200),
        s(1838, 1840, .digital, "160m", 500, "Narrow band modes"),
        s(1840, 1843, .digital, "160m", 2700, "All modes, digimodes"),
        s(1843, 2000, .allModes, "160m", 2700),
        // 80 m
        s(3500, 3510, .cw, "80m", 200, "Priority for intercontinental operation"),
        s(3510, 3560, .cw, "80m", 200, "Contest preferred"),
        s(3560, 3570, .cw, "80m", 200),
        s(3570, 3580, .digital, "80m", 200, "Narrow band modes, digimodes"),
        s(3580, 3590, .digital, "80m", 500, "Narrow band modes, digimodes"),
        s(3590, 3600, .unattended, "80m", 500, "Narrow band modes, digimodes unattended"),
        s(3600, 3620, .unattended, "80m", 2700, "All modes, digimodes unattended; SSB contest preferred"),
        s(3620, 3650, .allModes, "80m", 2700, "SSB contest preferred"),
        s(3650, 3700, .allModes, "80m", 2700),
        s(3700, 3775, .allModes, "80m", 2700, "SSB contest preferred"),
        s(3775, 3800, .allModes, "80m", 2700, "SSB contest preferred; priority for intercontinental operation"),
        // 60 m
        s(5351.5, 5354, .cw, "60m", 200, "CW, narrow band modes"),
        s(5354, 5366, .allModes, "60m", 2700, "USB recommended for voice"),
        s(5366, 5366.5, .digital, "60m", 20, "Weak signal narrow band modes"),
        // 40 m
        s(7000, 7040, .cw, "40m", 200),
        s(7040, 7047, .digital, "40m", 500, "Narrow band modes, digimodes"),
        s(7047, 7050, .unattended, "40m", 500, "Narrow band modes, digimodes unattended"),
        s(7050, 7053, .unattended, "40m", 2700, "All modes, digimodes unattended"),
        s(7053, 7060, .digital, "40m", 2700, "All modes, digimodes"),
        s(7060, 7100, .allModes, "40m", 2700, "SSB contest preferred"),
        s(7100, 7130, .allModes, "40m", 2700),
        s(7130, 7175, .allModes, "40m", 2700, "SSB contest preferred"),
        s(7175, 7200, .allModes, "40m", 2700, "SSB contest preferred; priority for intercontinental operation"),
        // 30 m
        s(10100, 10130, .cw, "30m", 200),
        s(10130, 10150, .digital, "30m", 500, "Narrow band modes, digimodes"),
        // 20 m
        s(14000, 14060, .cw, "20m", 200, "Contest preferred"),
        s(14060, 14070, .cw, "20m", 200),
        s(14070, 14089, .digital, "20m", 500, "Narrow band modes, digimodes"),
        s(14089, 14099, .unattended, "20m", 500, "Narrow band modes, digimodes unattended"),
        s(14099, 14101, .beacon, "20m", nil, "IBP, exclusively for beacons"),
        s(14101, 14112, .unattended, "20m", 2700, "All modes, digimodes unattended"),
        s(14112, 14125, .allModes, "20m", 2700),
        s(14125, 14300, .allModes, "20m", 2700, "SSB contest preferred"),
        s(14300, 14350, .allModes, "20m", 2700),
        // 17 m
        s(18068, 18095, .cw, "17m", 200),
        s(18095, 18105, .digital, "17m", 500, "Narrow band modes, digimodes"),
        s(18105, 18109, .unattended, "17m", 500, "Narrow band modes, digimodes unattended"),
        s(18109, 18111, .beacon, "17m", nil, "IBP, exclusively for beacons"),
        s(18111, 18120, .unattended, "17m", 2700, "All modes, digimodes unattended"),
        s(18120, 18168, .allModes, "17m", 2700),
        // 15 m
        s(21000, 21070, .cw, "15m", 200),
        s(21070, 21090, .digital, "15m", 500, "Narrow band modes, digimodes"),
        s(21090, 21110, .unattended, "15m", 500, "Narrow band modes, digimodes unattended"),
        s(21110, 21120, .unattended, "15m", 2700, "All modes (excluding SSB), digimodes unattended"),
        s(21120, 21149, .digital, "15m", 500, "Narrow band modes"),
        s(21149, 21151, .beacon, "15m", nil, "IBP, exclusively for beacons"),
        s(21151, 21450, .allModes, "15m", 2700),
        // 12 m
        s(24890, 24915, .cw, "12m", 200),
        s(24915, 24925, .digital, "12m", 500, "Narrow band modes, digimodes"),
        s(24925, 24929, .unattended, "12m", 500, "Narrow band modes, digimodes unattended"),
        s(24929, 24931, .beacon, "12m", nil, "IBP, exclusively for beacons"),
        s(24931, 24940, .unattended, "12m", 2700, "All modes, digimodes unattended"),
        s(24940, 24990, .allModes, "12m", 2700),
        // 10 m
        s(28000, 28070, .cw, "10m", 200),
        s(28070, 28120, .digital, "10m", 500, "Narrow band modes, digimodes"),
        s(28120, 28150, .unattended, "10m", 500, "Narrow band modes, digimodes unattended"),
        s(28150, 28190, .digital, "10m", 500, "Narrow band modes"),
        s(28190, 28199, .beacon, "10m", nil, "IBP, regional time shared beacons"),
        s(28199, 28201, .beacon, "10m", nil, "IBP, worldwide time shared beacons"),
        s(28201, 28225, .beacon, "10m", nil, "IBP, continuous duty beacons"),
        s(28225, 28300, .allModes, "10m", 2700, "All modes, beacons"),
        s(28300, 28320, .unattended, "10m", 2700, "All modes, digimodes unattended"),
        s(28320, 29000, .allModes, "10m", 2700),
        s(29000, 29100, .allModes, "10m", nil),
        s(29100, 29200, .fm, "10m", nil, "FM simplex, 10 kHz channels"),
        s(29200, 29300, .unattended, "10m", nil, "All modes, digimodes unattended"),
        s(29300, 29510, .satellite, "10m", nil, "Satellite links"),
        s(29520, 29590, .fm, "10m", 6000, "FM repeater input (RH1-RH8)"),
        s(29590, 29620, .fm, "10m", 6000, "FM calling channel, simplex repeater"),
        s(29620, 29700, .fm, "10m", 6000, "FM repeater output (RH1-RH8)"),
        // 6 m
        s(50000, 50030, .beacon, "6m", 500, "Synchronised beacon project (R1 50.000-010, R2 -020, R3 -030)"),
        s(50030, 50100, .cw, "6m", 500, "Telegraphy exclusive"),
        s(50100, 50130, .allModes, "6m", 2700, "SSB and telegraphy, intercontinental"),
        s(50130, 50200, .allModes, "6m", 2700, "SSB and telegraphy, international"),
        s(50200, 50300, .allModes, "6m", 2700, "SSB and telegraphy, general"),
        s(50300, 50400, .digital, "6m", 2700, "Narrow band modes, MGM; EME 50.310-320, MS 50.320-380"),
        s(50400, 50500, .beacon, "6m", 1000, "Beacons exclusive"),
        s(50500, 50620, .allModes, "6m", 12000),
        s(50620, 50750, .digital, "6m", 12000, "Digital communications"),
        s(50750, 51210, .allModes, "6m", 12000),
        s(51210, 51390, .fm, "6m", 12000, "FM/DV repeater input"),
        s(51390, 51410, .allModes, "6m", 12000),
        s(51410, 51590, .fm, "6m", 12000, "FM/DV simplex"),
        s(51590, 51810, .allModes, "6m", 12000),
        s(51810, 51990, .fm, "6m", 12000, "FM repeater output"),
        s(51990, 52000, .allModes, "6m", 12000),
        s(52000, 54000, .allModes, "6m", nil, "Where allocated"),
    ]

    static let broadcast: [BandSegment] = [
        s(148.5, 283.5, .broadcast, "LW", nil, "Long wave broadcasting"),
        s(526.5, 1606.5, .broadcast, "MW", nil, "Medium wave broadcasting"),
        s(2300, 2495, .broadcast, "120m BC", nil, "Tropical band"),
        s(3200, 3400, .broadcast, "90m BC", nil, "Tropical band"),
        s(3950, 4000, .broadcast, "75m BC", nil, "Region 1"),
        s(4750, 5060, .broadcast, "60m BC", nil, "Tropical band"),
        s(5900, 6200, .broadcast, "49m BC", nil),
        s(7200, 7450, .broadcast, "41m BC", nil),
        s(9400, 9900, .broadcast, "31m BC", nil),
        s(11600, 12100, .broadcast, "25m BC", nil),
        s(13570, 13870, .broadcast, "22m BC", nil),
        s(15100, 15800, .broadcast, "19m BC", nil),
        s(17480, 17900, .broadcast, "16m BC", nil),
        s(18900, 19020, .broadcast, "15m BC", nil),
        s(21450, 21850, .broadcast, "13m BC", nil),
        s(25670, 26100, .broadcast, "11m BC", nil),
    ]

    /// 40 channels, 10 kHz wide: 26.960-27.410 MHz.
    static let cb: [BandSegment] = [
        s(26960, 27410, .cb, "CB", 10000, "Citizens band, 40 channels"),
    ]

    static let centres: [BandMarker] = [
        m(1836, "CW QRP"),
        m(3555, "CW QRS"), m(3560, "CW QRP"), m(3630, "Digital voice"), m(3690, "SSB QRP"),
        m(3735, "Image"), m(3760, "Region 1 emergency"),
        m(7030, "CW QRP"), m(7070, "Digital voice"), m(7090, "SSB QRP"), m(7110, "Region 1 emergency"),
        m(7165, "Image"),
        m(10116, "CW QRP"),
        m(14055, "CW QRS"), m(14060, "CW QRP"), m(14130, "Digital voice"),
        m(14195, "DXpedition priority (±5 kHz)"), m(14230, "Image"), m(14285, "SSB QRP"),
        m(14300, "Global emergency"),
        m(18086, "CW QRP"), m(18130, "SSB QRP"), m(18150, "Digital voice"), m(18160, "Global emergency"),
        m(21055, "CW QRS"), m(21060, "CW QRP"), m(21180, "Digital voice"), m(21285, "SSB QRP"),
        m(21340, "Image"), m(21360, "Global emergency"),
        m(24906, "CW QRP"), m(24950, "SSB QRP"), m(24960, "Digital voice"),
        m(28055, "CW QRS"), m(28060, "CW QRP"), m(28330, "Digital voice"), m(28360, "SSB QRP"),
        m(28680, "Image"), m(29600, "FM calling"), m(29610, "FM simplex repeater"),
        m(50050, "CW (future international centre)"), m(50090, "CW intercontinental"),
        m(50110, "Intercontinental calling"), m(50150, "SSB"), m(50285, "Crossband"),
        m(50305, "PSK"), m(50510, "SSTV"), m(50550, "Image"), m(50600, "RTTY"),
        m(50630, "Digital voice calling"), m(51510, "FM calling"),
    ]

    /// CEPT channel numbers: 23, 24 and 25 are not in frequency order.
    static let cbChannels: [BandMarker] = {
        let khz: [Double] = [
            26965, 26975, 26985, 27005, 27015, 27025, 27035, 27055, 27065, 27075,
            27085, 27105, 27115, 27125, 27135, 27155, 27165, 27175, 27185, 27205,
            27215, 27225, 27255, 27235, 27245, 27265, 27275, 27285, 27295, 27305,
            27315, 27325, 27335, 27345, 27355, 27365, 27375, 27385, 27395, 27405,
        ]
        return khz.enumerated().map { m($0.element, "CB \($0.offset + 1)") }
    }()
}
