import XCTest
@testable import ShackCore

final class ShackCoreTests: XCTestCase {
    func testScopeGeometry() {
        let g = ScopeGeometry(lower: 7_000_000, upper: 7_100_000)
        XCTAssertEqual(g.span, 100_000)
        XCTAssertEqual(g.x(for: 7_050_000, width: 1000), 500)
        XCTAssertNil(g.x(for: 6_999_999, width: 1000))
        XCTAssertEqual(g.frequency(atX: 250, width: 1000), 7_025_000)
        XCTAssertEqual(g.frequency(atX: -5, width: 1000), 7_000_000)
    }

    /// A composition saved before the move (no fromMacro, no macroName)
    /// still loads.
    func testOldCompositionStillLoads() throws {
        let json = """
        {"zoom":1.5,"offsetX":2,"offsetY":3,"layers":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"text",
        "x":10,"y":20,"width":300,"height":40,"text":"CQ","fontName":"Helvetica-Bold","fontSize":30,
        "color":{"r":1,"g":1,"b":1,"a":1},"alignment":1,"outlineColor":{"r":0,"g":0,"b":0,"a":1},
        "outlineWidth":2,"path":""}]}
        """
        let d = try JSONDecoder().decode(SSTVCompositionData.self, from: Data(json.utf8))
        XCTAssertEqual(d.zoom, 1.5)
        XCTAssertNil(d.macroName)
        XCTAssertEqual(d.layers.first?.text, "CQ")
        XCTAssertNil(d.layers.first?.fromMacro)
        let again = try JSONDecoder().decode(SSTVCompositionData.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(again, d)
    }

    func testRadioMacros() throws {
        let list = SSTVMacros.radio
        XCTAssertEqual(list.map(\.name), ["CQCQ", "CQ REPLY", "R595", "R575QSB", "R454QRM", "PSEQSL", "73"])
        XCTAssertEqual(list[0].layers.map(\.text), ["CQ CQ SSTV", "{MYCALL}"])
        XCTAssertEqual(list[1].layers.count, 2)          // no middle text
        XCTAssertEqual(list[2].layers.count, 3)
        XCTAssertTrue(list.allSatisfy { $0.layers.allSatisfy { $0.fromMacro == true } })
        let enc = PropertyListEncoder()
        enc.outputFormat = .xml
        let back = try PropertyListDecoder().decode([SSTVMacro].self, from: enc.encode(list))
        XCTAssertEqual(back, list)
    }

    func testPlaceholders() {
        var p = SSTVPlaceholders()
        p.myCall = "IU0ABC"
        p.call = "K1XYZ"
        XCTAssertEqual(p.resolve("{call} DE {MYCALL}"), "K1XYZ DE IU0ABC")
        XCTAssertEqual(p.resolve("no placeholders"), "no placeholders")
        XCTAssertTrue(p.resolve("{UTC}").hasSuffix("Z"))
    }
}

final class ShackCoreMoreTests: XCTestCase {
    func testWorldLandParse() {
        let rings = WorldLand.parse("# comment\n0,0 10,0 10,10\n-5.5,1 bad 3,4\n\n")
        XCTAssertEqual(rings.count, 2)
        XCTAssertEqual(rings[0], [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10)])
        XCTAssertEqual(rings[1], [CGPoint(x: -5.5, y: 1), CGPoint(x: 3, y: 4)])
    }

    func testRadioApps() {
        XCTAssertEqual(RadioApp.allCases.map(\.title), ["PHONE", "CW", "RTTY", "FT8/4/2", "SSTV", "WEFAX", "NAVTEX", "DSC"])
        XCTAssertTrue(RadioApp.ft8.isFixedFrequency)
        XCTAssertFalse(RadioApp.cw.isDigital)
    }
}
