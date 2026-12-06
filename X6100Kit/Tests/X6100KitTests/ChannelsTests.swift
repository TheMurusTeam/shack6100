import XCTest
@testable import X6100Kit

final class ChannelsTests: XCTestCase {
    func testChannelFile() throws {
        let json = """
        {
        	"version":	1,
        	"channels":	[{
        			"name":	"NAVTEX MF",
        			"frequency":	517000,
        			"mode":	"USB-D",
        			"agc":	"FAST",
        			"pre":	false,
        			"att":	false
        		}, {
        			"name":	"4XZ \\"Haifa\\"",
        			"frequency":	9963000,
        			"mode":	"CWR",
        			"agc":	"SLOW",
        			"pre":	true,
        			"att":	true
        		}, {
        			"name":	"bad",
        			"frequency":	0,
        			"mode":	"AM"
        		}]
        }
        """
        let list = try ChannelFile.decode(Data(json.utf8))
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0], Channel(name: "NAVTEX MF", frequency: 517_000, mode: .usbData, agc: .fast))
        XCTAssertEqual(list[1].mode, .cwr)
        XCTAssertEqual(list[1].name, "4XZ \"Haifa\"")
        XCTAssertTrue(list[1].preamp && list[1].attenuator)
        let again = try ChannelFile.decode(ChannelFile.encode(list))
        XCTAssertEqual(again, list)
        XCTAssertTrue(String(decoding: ChannelFile.encode(list), as: UTF8.self).contains("\"mode\":\t\"CWR\""))
        XCTAssertThrowsError(try ChannelFile.decode(Data("[]".utf8)))
    }

    func testSchedule() {
        let csv = """
        kHz:75;Time(UTC):93;Days:59;ITU:49;Station:201;Lng:49;Target:62;Remarks:135;P:35;Start:60;Stop:60;
        9580;0000-2400;;VTC;Radio Vaticana;I;Eu;;1;;
        9580;2200-0200;Mo;CHN;China Radio Int.;C;FE;;1;;
        11750;0600-0700;Sa-Mo;B;Radio Voz Missionária;P;SAm;;1;;
        11765;0600-0700;;CHN;Sound of Hope;C;FE;;1;0112;0201
        """
        let s = BroadcastSchedule(text: csv)
        XCTAssertEqual(s.stations.count, 4)
        XCTAssertEqual(s.stations[2].name, "Radio Voz Missionaria")
        func date(_ str: String) -> Date { ISO8601DateFormatter().date(from: str)! }
        // Tuesday 01:00 UTC: CRI's Monday 22-02 is still on the air.
        let tue = date("2026-12-01T01:00:00Z")
        XCTAssertEqual(s.onAir(at: 9_580_000, now: tue).map(\.name), ["Radio Vaticana", "China Radio Int."])
        XCTAssertEqual(s.onAir(at: 9_581_500, now: tue).count, 2)
        XCTAssertEqual(s.onAir(at: 9_583_000, now: tue).count, 0)
        // Sa-Mo at 06:30: Sunday yes, Wednesday no.
        XCTAssertEqual(s.onAir(at: 11_750_000, now: date("2026-11-29T06:30:00Z")).count, 1)
        XCTAssertEqual(s.onAir(at: 11_750_000, now: date("2026-12-02T06:30:00Z")).count, 0)
        // Dates 1 Dec – 2 Jan.
        XCTAssertEqual(s.onAir(at: 11_765_000, now: date("2026-11-29T06:30:00Z")).count, 0)
        XCTAssertEqual(s.onAir(at: 11_765_000, now: date("2026-12-29T06:30:00Z")).count, 1)
        XCTAssertEqual(s.frequencies(from: 9_000_000, to: 12_000_000, onAirNow: false), [9_580_000, 11_750_000, 11_765_000])
    }
}
