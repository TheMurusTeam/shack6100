// Receive/transmit modes as the X6100 maps them onto CI-V.
//
// The firmware (ci_mode_2_x_mode / x_mode_2_ci_mode) knows LSB 00, USB 01,
// AM 02, CW 03, NFM 05, CW-R 07. The data variants (LSB-D/USB-D) are the same
// CI-V mode plus the data flag set with 1A 06.

public enum OperatingMode: String, CaseIterable, Sendable, Codable {
    case lsb, usb, lsbData, usbData, cw, cwr, am, nfm

    public var civMode: UInt8 {
        switch self {
        case .lsb, .lsbData: return 0x00
        case .usb, .usbData: return 0x01
        case .am: return 0x02
        case .cw: return 0x03
        case .nfm: return 0x05
        case .cwr: return 0x07
        }
    }

    public var isData: Bool { self == .lsbData || self == .usbData }

    /// True for the modes where the firmware honours the data flag.
    public var supportsDataFlag: Bool {
        switch self {
        case .lsb, .usb, .lsbData, .usbData: return true
        default: return false
        }
    }

    public var label: String {
        switch self {
        case .lsb: return "LSB"
        case .usb: return "USB"
        case .lsbData: return "LSB-D"
        case .usbData: return "USB-D"
        case .cw: return "CW"
        case .cwr: return "CW-R"
        case .am: return "AM"
        case .nfm: return "NFM"
        }
    }

    public init?(civMode: UInt8, data: Bool) {
        switch civMode {
        case 0x00: self = data ? .lsbData : .lsb
        case 0x01: self = data ? .usbData : .usb
        case 0x02: self = .am
        case 0x03: self = .cw
        case 0x05: self = .nfm
        case 0x07: self = .cwr
        default: return nil
        }
    }
}
