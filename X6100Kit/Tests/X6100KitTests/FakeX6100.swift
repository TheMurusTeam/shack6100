import Dispatch
import Foundation
@testable import X6100Kit

/// A pretend X6100 with 1KO125, for testing what the app does to the radio
/// (mode, filter, DSP) without one. It answers the CI-V commands the app
/// sends, as the firmware does where it matters here:
///
/// - the filter is kept per mode group (SSB: USB/LSB, DIGI: USB-D/LSB-D,
///   CW: CW/CW-R, AM, NFM), as the firmware's settings_manager;
/// - each band remembers its mode: tuning to another band brings that
///   band's mode, announced with a transceive 01 (and the frequency, 00);
/// - a mode set from CI-V takes `modeApplyDelay` to be applied (the
///   firmware switches the mode group's parameters on its own thread):
///   a filter written meanwhile goes to the old group;
/// - answers come `replyDelay` later.
///
/// Everything runs on the main queue, like Radio.
final class FakeX6100: RadioTransport, @unchecked Sendable {
    enum Group: Hashable { case ssb, digi, cw, am, nfm }

    static func group(_ m: OperatingMode) -> Group {
        switch m {
        case .lsb, .usb: return .ssb
        case .lsbData, .usbData: return .digi
        case .cw, .cwr: return .cw
        case .am: return .am
        case .nfm: return .nfm
        }
    }

    var replyDelay = 0.03
    /// Filter writes answered NG (a radio that will not take them).
    var rejectFilterWrites = false
    var modeApplyDelay = 0.05

    private(set) var frequency = 14_200_000
    private(set) var mode = OperatingMode.usb
    /// What the radio shows (the group of the mode applied).
    private var appliedGroup = Group.ssb
    var filters: [Group: (low: Int, high: Int)] = [.ssb: (50, 2900), .digi: (50, 2900), .cw: (300, 1000),
                                                   .am: (0, 5000), .nfm: (0, 6000)]
    var cwPitch = 600
    var functions: [UInt8: Bool] = [0x02: false, 0x22: false, 0x40: false]
    var notch = (on: false, auto: false, center: 1000, width: 50)
    /// The mode each band comes back to (band = the MHz range, coarse).
    var bandModes: [Int: OperatingMode] = [:]
    /// Every CI-V frame received, for the tests to look at.
    private(set) var received: [CIVFrame] = []
    /// Filter writes (7E 01 set) and the group they went to.
    private(set) var filterWrites: [(low: Int, high: Int, group: Group)] = []

    private var events: (@Sendable (TransportEvent) -> Void)?
    private var queue = DispatchQueue.main
    private var parser = CIVStreamParser()

    init(frequency: Int = 14_200_000, mode: OperatingMode = .usb) {
        self.frequency = frequency
        self.mode = mode
        appliedGroup = Self.group(mode)
        bandModes[Self.band(frequency)] = mode
    }

    static func band(_ hz: Int) -> Int {
        switch hz {
        case ..<2_000_000: return 160
        case ..<4_000_000: return 80
        case ..<6_000_000: return 60
        case ..<8_000_000: return 40
        case ..<11_000_000: return 30
        case ..<15_000_000: return 20
        case ..<19_000_000: return 17
        case ..<22_000_000: return 15
        case ..<25_000_000: return 12
        default: return 10
        }
    }

    /// The filter of the mode on screen (the applied group).
    var filter: (low: Int, high: Int) { filters[appliedGroup]! }
    var nr: Bool { functions[0x40] ?? false }
    var nb: Bool { functions[0x22] ?? false }

    // MARK: RadioTransport

    func connect(events: @escaping @Sendable (TransportEvent) -> Void, on queue: DispatchQueue) {
        self.events = events
        self.queue = queue
        queue.async { events(.state(.connected(radioName: "X6100"))) }
    }

    func disconnect() {
        let e = events
        queue.async { e?(.state(.disconnected)) }
    }

    func send(civ frame: [UInt8]) {
        for f in parser.feed(frame) {
            received.append(f)
            handle(f)
        }
    }

    func setAudioHandler(_ handler: (@Sendable ([Int16], UInt16) -> Void)?) {}
    func send(audio samples: [Int16]) {}

    // MARK: The radio

    private func reply(_ command: UInt8, _ payload: [UInt8] = [], to: UInt8 = CIVFrame.controllerAddress) {
        let frame = CIVFrame(to: to, from: CIVFrame.radioAddress, command: command, payload: payload)
        let e = events
        queue.asyncAfter(deadline: .now() + replyDelay) { e?(.civ(frame.bytes)) }
    }

    private func ok() { reply(CIVFrame.ok) }
    private func ng() { reply(CIVFrame.ng) }

    private func bcd4(_ v: Int) -> [UInt8] {
        [UInt8((v / 1000) % 10) << 4 | UInt8((v / 100) % 10), UInt8((v / 10) % 10) << 4 | UInt8(v % 10)]
    }

    private func unbcd4(_ b: ArraySlice<UInt8>) -> Int {
        let a = Array(b)
        return Int(a[0] >> 4) * 1000 + Int(a[0] & 0x0F) * 100 + Int(a[1] >> 4) * 10 + Int(a[1] & 0x0F)
    }

    /// The mode, as the radio does it: the group's parameters a moment
    /// later; the band remembers it; announced (transceive 01).
    private func apply(mode m: OperatingMode, announce: Bool) {
        mode = m
        bandModes[Self.band(frequency)] = m
        queue.asyncAfter(deadline: .now() + modeApplyDelay) { [weak self] in
            guard let self, self.mode == m else { return }
            self.appliedGroup = Self.group(m)
            if announce { self.reply(0x01, [m.civMode], to: CIVFrame.broadcastAddress) }
        }
    }

    /// A user on the radio: another mode.
    func userSetsMode(_ m: OperatingMode) { apply(mode: m, announce: true) }

    private func handle(_ f: CIVFrame) {
        let p = f.payload
        switch f.command {
        case 0x05:                                          // set frequency
            guard p.count >= 5, let hz = BCD.decodeLE(Array(p.prefix(5))) else { return ng() }
            let newBand = Self.band(hz) != Self.band(frequency)
            frequency = hz
            ok()
            reply(0x00, BCD.encodeLE(hz), to: CIVFrame.broadcastAddress)
            if newBand, let m = bandModes[Self.band(hz)], m != mode {
                apply(mode: m, announce: true)
            }
        case 0x25 where p.first == 0x00:                    // read frequency
            reply(0x25, [0x00] + BCD.encodeLE(frequency))
        case 0x06:                                          // set mode (data flag kept)
            guard let c = p.first else { return ng() }
            guard let m = OperatingMode(civMode: c, data: mode.isData && (c == 0x00 || c == 0x01)) else { return ng() }
            apply(mode: m, announce: true)
            ok()
        case 0x1A where p.first == 0x06:                    // data flag
            if p.count >= 2 {
                let on = p[1] != 0
                if let m = OperatingMode(civMode: mode.civMode, data: on), m.supportsDataFlag {
                    apply(mode: m, announce: false)
                }
                ok()
            } else {
                reply(0x1A, [0x06, mode.isData ? 1 : 0, 1])
            }
        case 0x26 where p.first == 0x00:                    // read mode and data
            reply(0x26, [0x00, mode.civMode, mode.isData ? 1 : 0, 1])
        case 0x7E where p.first == 0x01:                    // filter edges
            if p.count == 1 {
                let e = filter
                reply(0x7E, [0x01] + bcd4(e.low) + bcd4(e.high))
            } else if p.count == 5 {
                let low = unbcd4(p[1 ..< 3]), high = unbcd4(p[3 ..< 5])
                guard low < high, high <= 6000, !rejectFilterWrites else { return ng() }
                if appliedGroup == .cw {
                    // CW: the width, centred on the key tone (600 Hz).
                    let w = high - low
                    filters[.cw] = (max(0, cwPitch - w / 2), max(0, cwPitch - w / 2) + w)
                } else {
                    filters[appliedGroup] = (low, high)
                }
                filterWrites.append((low, high, appliedGroup))
                ok()
            } else { ng() }
        case 0x7E where p.first == 0x05:                    // busy: 1KO125 is here
            reply(0x7E, [0x05, 0x00])
        case 0x7E where p.first == 0x02:                    // notch
            if p.count == 1 {
                reply(0x7E, [0x02, notch.on ? 1 : 0, notch.auto ? 1 : 0] + bcd4(notch.center) + bcd4(notch.width))
            } else if p.count == 7 {
                notch = (p[1] != 0, p[2] != 0, unbcd4(p[3 ..< 5]), unbcd4(p[5 ..< 7]))
                ok()
            } else { ng() }
        case 0x16 where p.count == 1:                       // read a function
            reply(0x16, [p[0], (functions[p[0]] ?? false) ? 1 : 0])
        case 0x16 where p.count == 2:                       // set a function
            functions[p[0]] = p[1] != 0
            ok()
        default:
            ng()                                            // the rest: not needed here
        }
    }
}
