/// One field of the station identity kept on the radio, as 7E 03 numbers
/// it (1KO125 only).
public enum StationField: UInt8, CaseIterable, Sendable {
    case callsign = 0x00    // p_callsign
    case locator = 0x01     // p_qth (the Maidenhead locator)
    case qth = 0x02         // p_op_qth (the operator's town)
    case name = 0x03        // p_op_name

    public var label: String {
        switch self {
        case .callsign: return "call"
        case .locator: return "loc"
        case .qth: return "qth"
        case .name: return "name"
        }
    }
}

/// The station identity: who is transmitting. Read from the radio with
/// 7E 03, so the user sets it in one place (the radio) and every keyboard
/// mode of the app (RTTY now, FT8 and SSTV later) uses the same values.
/// Empty strings are fields not set on the radio.
public struct StationInfo: Equatable, Sendable {
    public var callsign: String
    public var locator: String
    public var qth: String
    public var name: String

    public init(callsign: String = "", locator: String = "", qth: String = "", name: String = "") {
        self.callsign = callsign
        self.locator = locator
        self.qth = qth
        self.name = name
    }

    public subscript(field: StationField) -> String {
        get {
            switch field {
            case .callsign: return callsign
            case .locator: return locator
            case .qth: return qth
            case .name: return name
            }
        }
        set {
            switch field {
            case .callsign: callsign = newValue
            case .locator: locator = newValue
            case .qth: qth = newValue
            case .name: name = newValue
            }
        }
    }

    /// One line for logs: `call=IK1ABC loc=JN45 qth=Torino name=Mario`.
    public var logDescription: String {
        StationField.allCases.map { "\($0.label)=\(self[$0].isEmpty ? "(empty)" : self[$0])" }
            .joined(separator: " ")
    }
}
