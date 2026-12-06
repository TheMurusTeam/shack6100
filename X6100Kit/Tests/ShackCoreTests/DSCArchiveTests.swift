import XCTest
@testable import ShackCore
import X6100Kit

final class DSCArchiveTests: XCTestCase {
    private func call(_ id: Int) throws -> DSCCall {
        let json = """
        {"id":\(id),"time":\(1_700_000_000 + id),"channelHz":8414500,"category":{"routine":{}},
         "categoryName":"ROUTINE","formatName":"INDIVIDUAL","fromKind":{"ship":{}},"toKind":{"coast":{}},
         "fromID":"247123456","toID":"002470001","fromWhere":"Italy","toWhere":"Italy - coast",
         "summary":"Test","endOfSequence":117,"isVerified":true,"eccUnknown":false,
         "fields":[{"key":"Format","value":"Individual","highlight":{"ok":{}}}],
         "distressID":"","rawTotal":10,"rawValid":9,"repaired":1,"audioCentre":1700,"symbols":[120,120]}
        """
        return try JSONDecoder().decode(DSCCall.self, from: Data(json.utf8))
    }

    private var url: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("dsc_archive_test_\(name.hashValue).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
    }

    func testKeepsNewestAndReloads() throws {
        try? FileManager.default.removeItem(at: url)
        let a = DSCArchive(url: url)
        for i in 1...(DSCArchive.keep + 20) { a.add(DSCEntry(call: try call(i))) }
        XCTAssertEqual(a.entries.count, DSCArchive.keep)
        XCTAssertEqual(a.entries.first?.call.id, DSCArchive.keep + 20)
        let b = DSCArchive(url: url)
        XCTAssertEqual(b.entries.count, DSCArchive.keep)
        XCTAssertEqual(b.newest.count, DSCArchive.shownAtStart)
        XCTAssertEqual(b.newest.first?.call.id, DSCArchive.keep + 20)
        XCTAssertEqual(b.maxID, DSCArchive.keep + 20)
        XCTAssertEqual(b.newest.first?.call.fields.first?.highlight, .ok)
        XCTAssertEqual(b.newest.first?.call.quality, 90)
    }

    func testUpdateKeepsReplyLink() throws {
        try? FileManager.default.removeItem(at: url)
        let a = DSCArchive(url: url)
        a.add(DSCEntry(call: try call(1)))
        a.add(DSCEntry(call: try call(2), replyTo: 1))
        var first = a.entries[1]
        first.answeredBy = 2
        a.update(first)
        let b = DSCArchive(url: url)
        XCTAssertEqual(b.entries.map(\.call.id), [2, 1])
        XCTAssertEqual(b.entries[0].replyTo, 1)
        XCTAssertEqual(b.entries[1].answeredBy, 2)
    }
}
