import XCTest
@testable import X6100Kit

final class DXClusterTests: XCTestCase {
    func testClusterSpot() {
        let s = DXSpot.parse("DX de IK2ABC:    14025.0  JA1XYZ       CW 579 strong in EU        1432Z")
        XCTAssertEqual(s?.frequency, 14_025_000)
        XCTAssertEqual(s?.call, "JA1XYZ")
        XCTAssertEqual(s?.spotter, "IK2ABC")
        XCTAssertEqual(s?.comment, "CW 579 strong in EU")
        XCTAssertEqual(s?.mode, "CW")
        XCTAssertEqual(s?.source, .cluster)
        // With a locator after the time; SSB without a mode word.
        let t = DXSpot.parse("DX de W1AW-2:     3791.5  EA8/DL1ABC   tnx QSO 73     2059Z FN31\u{7}\u{7}")
        XCTAssertEqual(t?.frequency, 3_791_500)
        XCTAssertEqual(t?.call, "EA8/DL1ABC")
        XCTAssertEqual(t?.comment, "tnx QSO 73")
        XCTAssertNil(t?.mode)
    }

    func testRBNSpots() {
        let cw = DXSpot.parse("DX de DK8NE-#:    14025.1  JA1XYZ         CW    12 dB  25 WPM  CQ      1432Z")
        XCTAssertEqual(cw?.source, .rbn)
        XCTAssertEqual(cw?.frequency, 14_025_100)
        XCTAssertEqual(cw?.mode, "CW")
        let ft8 = DXSpot.parse("DX de KM3T-#:     14074.0  VK2XYZ         FT8   -12 dB  1205 Hz        1433Z")
        XCTAssertEqual(ft8?.mode, "FT8")
        XCTAssertEqual(ft8?.call, "VK2XYZ")
    }

    func testNotSpots() {
        XCTAssertNil(DXSpot.parse("WWV de W0MU <18>:   SFI=164, A=5, K=3"))
        XCTAssertNil(DXSpot.parse("To ALL de IK2ABC: hello"))
        XCTAssertNil(DXSpot.parse("Please enter your call:"))
        XCTAssertNil(DXSpot.parse("DX de IK2ABC: abc DEF comment 1200Z"))
    }

    func testStore() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var store = DXSpotStore(maxAge: 600)
        func spot(_ call: String, _ hz: Int, _ src: DXSpot.Source, _ dt: TimeInterval, _ c: String = "") -> DXSpot {
            DXSpot(frequency: hz, call: call, spotter: "X", comment: c, mode: nil, source: src, time: t0 + dt)
        }
        XCTAssertTrue(store.add(spot("JA1XYZ", 14_025_000, .cluster, 0, "loud")))
        // The same station from a skimmer: one spot, the person's comment kept.
        XCTAssertFalse(store.add(spot("JA1XYZ", 14_025_000, .rbn, 60)))
        XCTAssertEqual(store.spots.count, 1)
        XCTAssertEqual(store.spots[0].comment, "loud")
        XCTAssertEqual(store.spots[0].time, t0 + 60)
        // Moved 200 Hz: replaced.
        XCTAssertTrue(store.add(spot("JA1XYZ", 14_025_200, .rbn, 90)))
        XCTAssertEqual(store.spots.count, 1)
        // Another band: a second spot.
        store.add(spot("JA1XYZ", 7_025_000, .rbn, 100))
        store.add(spot("VK2XYZ", 14_074_000, .rbn, 100))
        XCTAssertEqual(store.spots(in: 14_000_000...14_350_000).count, 2)
        // Expiry.
        XCTAssertTrue(store.prune(now: t0 + 695))
        XCTAssertEqual(store.spots.count, 2)
    }

    func testTelnet() {
        var r = TelnetLineReader()
        // IAC WILL ECHO, IAC DO SGA, text, CRLF, a prompt without newline.
        var d = Data([255, 251, 1, 255, 253, 3])
        d.append(Data("Welcome\r\nDX de K1AB: 7025.0 W1XYZ CW 1200Z\r\n".utf8))
        d.append(Data("login: ".utf8))
        let lines = r.feed(d)
        XCTAssertEqual(lines, ["Welcome", "DX de K1AB: 7025.0 W1XYZ CW 1200Z"])
        XCTAssertEqual(r.partial, "login: ")
        XCTAssertTrue(TelnetLineReader.isLoginPrompt(r.partial))
        XCTAssertTrue(TelnetLineReader.isLoginPrompt("Please enter your call:"))
        XCTAssertFalse(TelnetLineReader.isLoginPrompt("Welcome"))
    }

    func testNodeParse() {
        XCTAssertEqual(DXClusterNode.parse("dxc.ve7cc.net")?.port, 23)
        XCTAssertEqual(DXClusterNode.parse("gb7djk.dxcluster.net:7300")?.port, 7300)
        XCTAssertNil(DXClusterNode.parse("bad host:12"))
        XCTAssertNil(DXClusterNode.parse("host:0"))
        XCTAssertNil(DXClusterNode.parse(""))
    }
}
