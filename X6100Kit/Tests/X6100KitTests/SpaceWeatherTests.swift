import XCTest
@testable import X6100Kit

final class SpaceWeatherTests: XCTestCase {
    func testParse() throws {
        let kp = #"[{"time_tag":"2026-11-28T12:00:00","Kp":2.67,"a_running":12,"station_count":8},{"time_tag":"2026-11-28T15:00:00","Kp":3.67,"a_running":22,"station_count":8}]"#
        let k = try XCTUnwrap(SpaceWeather.parseKp(Data(kp.utf8)))
        XCTAssertEqual(k.map(\.value), [2.67, 3.67])

        let x = #"[{"time_tag": "2026-11-28T18:50:00Z", "satellite": 18, "flux": 5.0e-09, "energy": "0.05-0.4nm"}, {"time_tag": "2026-11-28T18:50:00Z", "satellite": 18, "flux": 2.165e-06, "energy": "0.1-0.8nm"}]"#
        let xr = try XCTUnwrap(SpaceWeather.parseXray(Data(x.utf8)))
        XCTAssertEqual(xr.count, 1)
        XCTAssertEqual(SpaceWeather.flareClass(xr[0].value), "C2.2")
        XCTAssertEqual(SpaceWeather.flareClass(1.2e-5), "M1.2")
        XCTAssertEqual(SpaceWeather.flareClass(3e-9), "A0.3")

        let sc = #"{"0": {"R": {"Scale": "1"}, "S": {"Scale": "0"}, "G": {"Scale": "2"}}, "1": {"R": {"Scale": null}}}"#
        XCTAssertEqual(SpaceWeather.parseScales(Data(sc.utf8)), SpaceWeather.Scales(r: 1, s: 0, g: 2))

        XCTAssertEqual(SpaceWeather.parseSummary(Data(#"[{"bt": 7, "bz_gsm": -4, "time_tag": "2026-11-28T18:49:00Z"}]"#.utf8), key: "bz_gsm"), -4)
        XCTAssertEqual(SpaceWeather.parseSummary(Data(#"[{"flux":91,"time_tag":"2026-11-27T20:00:00"}]"#.utf8), key: "flux"), 91)

        let drap = """
        # Product: D-Region Absorption
        #  X-RAY Message : Normal X-ray Background
        #  Proton Message : Normal Proton Background
        # Frequency (MHz) as a function of Latitude and Longitude
              -178 -174  178
        ---------------------
         89 |  0.0  0.0  2.5
         87 |  0.0  0.1  0.0
        """
        let a = try XCTUnwrap(SpaceWeather.parseAbsorption(Data(drap.utf8)))
        XCTAssertEqual(a.latitudes, [89, 87])
        XCTAssertEqual(a.value(latitude: 88.4, longitude: 179), 2.5)
        XCTAssertEqual(a.value(latitude: 86, longitude: -175), 0.1)
        XCTAssertEqual(a.maximum, 2.5)
        XCTAssertEqual(a.protonMessage, "Normal Proton Background")
    }
}
