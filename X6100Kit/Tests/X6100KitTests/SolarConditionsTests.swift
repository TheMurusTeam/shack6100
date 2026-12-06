import XCTest
@testable import X6100Kit

final class SolarConditionsTests: XCTestCase {
    let xml = """
    <?xml version="1.0" encoding="utf-8"?>
    <solar><solardata>
    <source url="http://www.hamqsl.com/solar.html">N0NBH</source>
    <updated> 27 Nov 2026 0146 GMT</updated>
    <solarflux>87</solarflux><aindex> 4</aindex><kindex> 2</kindex><sunspots>22</sunspots>
    <calculatedconditions>
    <band name="80m-40m" time="day">Fair</band>
    <band name="30m-20m" time="day">Fair</band>
    <band name="17m-15m" time="day">Poor</band>
    <band name="12m-10m" time="day">Poor</band>
    <band name="80m-40m" time="night">Good</band>
    <band name="30m-20m" time="night">Fair</band>
    <band name="17m-15m" time="night">Poor</band>
    <band name="12m-10m" time="night">Poor</band>
    </calculatedconditions>
    <calculatedvhfconditions>
    <phenomenon name="vhf-aurora" location="northern_hemi">Band Closed</phenomenon>
    </calculatedvhfconditions>
    <geomagfield>QUIET</geomagfield><signalnoise>S1-S2</signalnoise>
    </solardata></solar>
    """

    func testParse() throws {
        let c = try XCTUnwrap(SolarConditions.parse(Data(xml.utf8)))
        XCTAssertEqual(c.groups.map(\.name), ["80m-40m", "30m-20m", "17m-15m", "12m-10m"])
        XCTAssertEqual(c.groups[0].day, .fair)
        XCTAssertEqual(c.groups[0].night, .good)
        XCTAssertEqual(c.groups[3].night, .poor)
        XCTAssertEqual(c.solarFlux, "87")
        XCTAssertEqual(c.kIndex, "2")
        XCTAssertEqual(c.geomagField, "QUIET")
        XCTAssertEqual(c.updated, "27 Nov 2026 0146 GMT")
        XCTAssertNil(SolarConditions.parse(Data("<solar></solar>".utf8)))
        XCTAssertNil(SolarConditions.parse(Data("not xml".utf8)))
    }

    func testSun() {
        // JN55 (about 45.5 N, 11 E), 27 Nov 2026.
        let lat = 45.5, lon = 11.0
        func utc(_ h: Int, _ m: Int) -> Date {
            var c = DateComponents()
            c.year = 2026; c.month = 11; c.day = 27; c.hour = h; c.minute = m
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "UTC")!
            return cal.date(from: c)!
        }
        XCTAssertFalse(Sun.isDay(at: utc(2, 0), latitude: lat, longitude: lon))
        XCTAssertTrue(Sun.isDay(at: utc(11, 0), latitude: lat, longitude: lon))
        // Noon elevation in late November at 45.5 N: about 23 degrees.
        XCTAssertEqual(Sun.elevation(at: utc(11, 15), latitude: lat, longitude: lon), 23, accuracy: 2)
        // Sunrise there around 06:30 UTC, sunset around 15:45 UTC.
        let rise = Sun.nextChange(after: utc(2, 0), latitude: lat, longitude: lon)!
        XCTAssertEqual(rise.timeIntervalSince(utc(6, 30)), 0, accuracy: 25 * 60)
        let set = Sun.nextChange(after: utc(11, 0), latitude: lat, longitude: lon)!
        XCTAssertEqual(set.timeIntervalSince(utc(15, 45)), 0, accuracy: 25 * 60)
    }
}
