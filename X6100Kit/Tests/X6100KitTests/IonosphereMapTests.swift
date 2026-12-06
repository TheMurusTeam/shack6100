import XCTest
@testable import X6100Kit

final class IonosphereMapTests: XCTestCase {
    /// A synthetic map: class 3 west of 0°, class 9 east, a black grid line
    /// on the equator; the frame and the margins white.
    func testClasses() throws {
        let w = 562, h = 576
        var rgb = [UInt8](repeating: 255, count: w * h * 3)
        func set(_ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8)) {
            let i = (y * w + x) * 3
            rgb[i] = c.0; rgb[i + 1] = c.1; rgb[i + 2] = c.2
        }
        let mid = (IonosphereMap.west + IonosphereMap.east) / 2
        let equator = (IonosphereMap.north + IonosphereMap.south) / 2
        for y in IonosphereMap.north ... IonosphereMap.south {
            for x in IonosphereMap.west ... IonosphereMap.east {
                let frame = x == IonosphereMap.west || x == IonosphereMap.east || y == IonosphereMap.north || y == IonosphereMap.south
                set(x, y, frame || y == equator ? (0, 0, 0) : x < mid ? IonosphereMap.palette[2] : IonosphereMap.palette[8])
            }
        }
        let map = try XCTUnwrap(IonosphereMap(rgb: rgb, width: w, height: h))
        XCTAssertEqual(map.foF2Class(latitude: 42, longitude: -70), 3)
        XCTAssertEqual(map.foF2Class(latitude: 42, longitude: 12.5), 9)
        // On the grid line: the nearest colour.
        XCTAssertNotNil(map.foF2Class(latitude: 0, longitude: 100))
        XCTAssertEqual(IonosphereMap.nvisBands(foF2: 4), [160, 80])
        XCTAssertNil(IonosphereMap(rgb: [UInt8](repeating: 255, count: w * h * 3), width: w, height: h))
        XCTAssertNil(IonosphereMap(rgb: rgb, width: 100, height: 100))
    }
}
