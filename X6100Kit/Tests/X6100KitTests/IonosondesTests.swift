import XCTest
@testable import X6100Kit

final class IonosondesTests: XCTestCase {
    /// Four entries of KC2G's stations.json (2026-11-28): two fresh, one
    /// old, one fresh with too low a confidence.
    private let json = #"""
    [{"fof2": 3.25, "foes": null, "station": {"name": "Rome, Italy", "latitude": "41.8", "code": "RO041", "longitude": "12.5"}, "cs": 100.0, "hmf2": 245.1, "mufd": 9.395, "time": "2026-11-28T18:30:00"},
     {"fof2": 8.75, "foes": 2.625, "station": {"name": "Millstone Hill, MA, USA", "latitude": "42.6", "code": "MHJ45", "longitude": "288.5"}, "cs": -1.0, "hmf2": null, "mufd": 31.02, "time": "2026-11-28T18:30:00"},
     {"fof2": 8.6, "foes": 3.6, "station": {"name": "Austin, TX, USA", "latitude": "30.4", "code": "AU930", "longitude": "262.3"}, "cs": 100.0, "mufd": 28.827, "time": "2026-03-19T22:10:05"},
     {"fof2": 4.95, "foes": null, "station": {"name": "Dourbes, Belgium", "latitude": "50.1", "code": "DB049", "longitude": "4.6"}, "cs": 10.0, "mufd": 12.3, "time": "2026-11-28T18:15:01"}]
    """#

    func testParse() throws {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let now = try XCTUnwrap(f.date(from: "2026-11-28 18:45"))
        let list = try XCTUnwrap(Ionosondes.parse(Data(json.utf8), now: now))
        XCTAssertEqual(list.map(\.code), ["RO041", "MHJ45"])
        XCTAssertEqual(list[1].longitude, -71.5, accuracy: 0.01)
        XCTAssertNil(list[1].confidence)
        XCTAssertEqual(list[0].muf ?? 0, 9.395, accuracy: 0.001)

        // From JN61 (Rome's square) Rome is the nearest with a MUF.
        let me = try XCTUnwrap(Maidenhead.coordinates("JN61"))
        let n = try XCTUnwrap(Ionosondes.nearest(list, latitude: me.latitude, longitude: me.longitude, having: \.muf))
        XCTAssertEqual(n.station.code, "RO041")
        XCTAssertLessThan(n.km, 100)
        // Only Millstone Hill has foEs.
        XCTAssertEqual(Ionosondes.nearest(list, latitude: me.latitude, longitude: me.longitude, having: \.foEs)?.station.code, "MHJ45")

        XCTAssertEqual(Ionosondes.bandsOpen(muf: 9.4), [80, 60, 40])
        XCTAssertEqual(Ionosondes.bandsOpen(muf: 31).last, 10)
        XCTAssertNil(Ionosondes.parse(Data("{}".utf8)))

        // Two ionosondes in Rome: the one with a confidence score.
        var other = list[0]
        other.code = "RM041"
        other.confidence = nil
        other.muf = 10.24
        let two = [other, list[0]]
        XCTAssertEqual(Ionosondes.nearest(two, latitude: me.latitude, longitude: me.longitude, having: \.muf)?.station.code, "RO041")
    }
}
