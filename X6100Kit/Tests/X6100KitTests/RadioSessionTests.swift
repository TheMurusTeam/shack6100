import Foundation
import XCTest
@testable import X6100Kit

/// What the apps do to the radio (mode, filter, DSP) when they open,
/// against a pretend X6100 (FakeX6100). Each app sets its own; nothing is
/// put back.
final class RadioSessionTests: XCTestCase {
    typealias Session = RadioSettingsSession

    @MainActor private func wait(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// A radio connected to `fake`, its first reads answered.
    @MainActor private func connected(_ fake: FakeX6100) -> Radio {
        let radio = Radio()
        radio.connect(using: fake)
        wait(1.0)
        return radio
    }

    static let dsc = FilterEdges(low: 400, high: 1600)
    static let wefax = FilterEdges(low: 600, high: 2400)

    @MainActor private func check(_ fake: FakeX6100, mode: OperatingMode, filter: (Int, Int)?, nr: Bool? = nil,
                                  _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(fake.mode, mode, "\(what): mode", file: file, line: line)
        if let filter {
            XCTAssertEqual(fake.filter.low, filter.0, "\(what): filter low", file: file, line: line)
            XCTAssertEqual(fake.filter.high, filter.1, "\(what): filter high", file: file, line: line)
        }
        if let nr { XCTAssertEqual(fake.nr, nr, "\(what): NR", file: file, line: line) }
    }

    func testPhoneRules() {
        XCTAssertEqual(Session.Bands.kind(of: 14_200_000), .amateur)
        XCTAssertEqual(Session.Bands.kind(of: 7_100_000), .amateur)
        XCTAssertEqual(Session.Bands.kind(of: 7_300_000), .broadcast)        // 41 m (Region 1)
        XCTAssertEqual(Session.Bands.kind(of: 999_000), .broadcast)
        XCTAssertEqual(Session.Bands.kind(of: 6_070_000), .broadcast)
        XCTAssertEqual(Session.Bands.kind(of: 8_414_500), .other)
        XCTAssertEqual(Session.Bands.sideband(at: 7_100_000), .lsb)
        XCTAssertEqual(Session.Bands.sideband(at: 3_700_000), .lsb)
        XCTAssertEqual(Session.Bands.sideband(at: 5_360_000), .usb)          // 60 m
        XCTAssertEqual(Session.Bands.sideband(at: 14_200_000), .usb)
        XCTAssertEqual(Session.Profile.phone(at: 7_100_000).mode, .fixed(.lsb))
        XCTAssertEqual(Session.Profile.phone(at: 7_100_000).filter, .edges(FilterEdges(low: 100, high: 3000)))
        XCTAssertEqual(Session.Profile.phone(at: 6_070_000).mode, .fixed(.am))
        XCTAssertEqual(Session.Profile.phone(at: 6_070_000).filter, .edges(FilterEdges(low: 0, high: 5000)))
        XCTAssertEqual(Session.Profile.phone(at: 8_414_500).mode, .fixed(.am))
        XCTAssertEqual(Session.Profile.phone(at: 8_414_500).filter, .edges(FilterEdges(low: 0, high: 5000)))
        XCTAssertEqual(Session.Bands.kind(of: 27_205_000), .cb)
        XCTAssertEqual(Session.Profile.phone(at: 27_205_000).mode, .fixed(.usb))
        XCTAssertEqual(Session.Profile.phone(at: 27_555_000).mode, .fixed(.usb))     // freeband
    }

    /// PHONE (USB, NR on, 500 Hz) → DSC → WEFAX → SSTV → PHONE, the way
    /// the panels do it: each app its own mode, filter and DSP.
    func testSwitchingApps() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 14_200_000, mode: .usbData)
            fake.functions[0x40] = true
            fake.filters[.digi] = (1000, 1500)
            let radio = connected(fake)
            let session = Session(radio: radio)
            session.enterPhone()                    // at connection: nothing
            wait(1)
            check(fake, mode: .usbData, filter: (1000, 1500), nr: true, "PHONE at connection")

            session.exit()
            session.enter(mode: .usbData, filter: Self.dsc)
            wait(3)
            check(fake, mode: .usbData, filter: (400, 1600), nr: false, "DSC")

            session.exit()
            session.enter(mode: .usbData, filter: Self.wefax)
            wait(3)
            check(fake, mode: .usbData, filter: (600, 2400), nr: false, "WEFAX")

            session.exit()
            session.enter(.sstv)
            wait(3)
            check(fake, mode: .usbData, filter: (1000, 2500), nr: false, "SSTV on 20 m")

            session.exit()
            session.enterPhone()
            wait(3)
            check(fake, mode: .usb, filter: (100, 3000), nr: false, "back to PHONE on 20 m")
        }
    }

    /// SSTV: LSB-D on 40 m, USB-D on 20 m, following the frequency.
    func testSSTVSideband() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 7_165_000, mode: .usbData)
            let radio = connected(fake)
            let session = Session(radio: radio)
            session.enter(.sstv)
            wait(3)
            check(fake, mode: .lsbData, filter: (1000, 2500), nr: false, "SSTV on 40 m")
            radio.setFrequency(14_230_000)
            wait(3)
            check(fake, mode: .usbData, filter: (1000, 2500), nr: false, "SSTV on 20 m")
            session.exit()
        }
    }

    /// PHONE sets once: then the user's filter stays.
    func testPhoneThenUser() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 7_100_000, mode: .usbData)
            let radio = connected(fake)
            let session = Session(radio: radio)
            session.enter(mode: .usbData, filter: Self.dsc)
            wait(3)
            session.exit()
            session.enterPhone()
            wait(3)
            check(fake, mode: .lsb, filter: (100, 3000), "PHONE on 40 m")
            radio.setFilterEdges(FilterEdges(low: 50, high: 3000))      // the user
            wait(12)
            check(fake, mode: .lsb, filter: (50, 3000), "the user's filter stays")
            radio.setFrequency(6_070_000)                               // to 49 m: no rule there
            wait(2)
            XCTAssertNotEqual(fake.mode, .am, "PHONE: the rule only when PHONE opens")
        }
    }

    /// PHONE on a band it has no memory of: the band's rule, then the user's;
    /// not while a digital app keeps its mode.
    func testPhoneBand() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 14_200_000, mode: .usb)
            let radio = connected(fake)
            let session = Session(radio: radio)
            radio.setFrequency(6_070_000)
            wait(1)
            session.enterPhoneBand()
            wait(3)
            check(fake, mode: .am, filter: (0, 3000), "first time on 49 m")
            radio.setFrequency(27_205_000)
            wait(1)
            session.enterPhoneBand()
            wait(3)
            check(fake, mode: .usb, filter: (100, 3000), "first time on CB")
            session.enter(mode: .usbData, filter: Self.dsc)
            wait(2)
            radio.setFrequency(7_100_000)
            wait(1)
            session.enterPhoneBand()
            wait(2)
            XCTAssertEqual(fake.mode, .usbData, "a digital app keeps its mode")
        }
    }

    func testPhoneBroadcastAndOther() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 6_070_000, mode: .usbData)
            let radio = connected(fake)
            let session = Session(radio: radio)
            session.enter(mode: .usbData, filter: Self.wefax)
            wait(2)
            session.exit()
            session.enterPhone()
            wait(3)
            check(fake, mode: .am, filter: (0, 3000), "PHONE on 49 m")

            radio.setFrequency(8_414_500)
            wait(1)
            session.enter(mode: .usbData, filter: Self.dsc)
            wait(2)
            session.exit()
            session.enterPhone()
            wait(3)
            check(fake, mode: .am, filter: (0, 3000), "PHONE on 8414.5 kHz")
        }
    }

    /// DSC on another band right after opening (the radio brings that
    /// band's mode, LSB): USB-D and the filter all the same.
    func testBandChangeOnEntering() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 14_200_000, mode: .usb)
            fake.bandModes[40] = .lsb
            let radio = connected(fake)
            let session = Session(radio: radio)
            session.enter(mode: .usbData, filter: Self.dsc)
            radio.setFrequency(7_100_000)
            wait(5)
            check(fake, mode: .usbData, filter: (400, 1600), nr: false, "DSC after a band change")
        }
    }

    /// SSTV: USB-D on every band (40 m too), its filter, DSP off and kept off.
    func testSSTVAlwaysUSBData() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 7_171_000, mode: .lsb)
            fake.bandModes[20] = .usb
            fake.functions[0x40] = true
            let radio = connected(fake)
            let session = Session(radio: radio)
            session.enter(.sstv)
            wait(3)
            check(fake, mode: .usbData, filter: (1000, 2500), nr: false, "SSTV on 40 m")
            fake.functions[0x40] = true                     // the user, on the radio
            wait(3)
            XCTAssertFalse(fake.nr, "SSTV: NR off again")
            radio.setFrequency(14_230_000)                  // the 20 m memory: USB
            wait(4)
            check(fake, mode: .usbData, filter: (1000, 2500), "SSTV on 20 m")
        }
    }

    func testCW() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 14_030_000, mode: .usbData)
            fake.functions[0x40] = true
            let radio = connected(fake)
            let session = Session(radio: radio)
            session.enter(.cw)
            wait(4)
            check(fake, mode: .cw, filter: (350, 850), nr: true, "CW: 500 Hz on the pitch, the user's DSP")
        }
    }

    /// A slow radio, and one that applies a mode change late.
    func testSlowRadio() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 14_200_000, mode: .usb)
            fake.replyDelay = 0.4
            fake.modeApplyDelay = 1.2
            let radio = connected(fake)
            wait(1)
            let session = Session(radio: radio)
            session.enter(mode: .usbData, filter: Self.wefax)
            wait(8)
            check(fake, mode: .usbData, filter: (600, 2400), nr: false, "WEFAX, slow radio")
        }
    }

    /// The mode changed on the radio while an app is open: back.
    func testModeChangedOnTheRadio() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 14_200_000, mode: .usb)
            let radio = connected(fake)
            let session = Session(radio: radio)
            session.enter(mode: .usbData, filter: Self.wefax)
            wait(3)
            fake.filters[.digi] = (50, 2900)
            fake.userSetsMode(.lsb)
            wait(5)
            check(fake, mode: .usbData, filter: (600, 2400), "WEFAX again")
        }
    }

    /// A radio that does not take the filter: tried a few times, then the
    /// app is told.
    func testFilterFailureReported() {
        MainActor.assumeIsolated {
            let fake = FakeX6100(frequency: 14_200_000, mode: .usb)
            fake.rejectFilterWrites = true
            let radio = connected(fake)
            let session = Session(radio: radio)
            var failed: FilterEdges?
            session.onFilterFailed = { failed = $0 }
            session.enter(mode: .usbData, filter: Self.wefax)
            wait(30)
            XCTAssertEqual(failed, Self.wefax)
            let writes = fake.received.filter { $0.command == 0x7E && $0.payload.count == 5 }.count
            XCTAssertEqual(writes, Session.maxFilterAttempts)
        }
    }
}
