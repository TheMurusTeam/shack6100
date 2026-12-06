import XCTest
@testable import X6100Kit

final class BandPlanTests: XCTestCase {
    let plan = BandPlan.region1

    func testSegmentsAreSortedAndDoNotOverlapWithinALayer() {
        // Broadcast and amateur bands may touch (41 m BC starts at 7200 where
        // 40 m ends) but no two segments of the plan may overlap.
        for (a, b) in zip(plan.segments, plan.segments.dropFirst()) {
            XCTAssertLessThan(a.lower, a.upper, "\(a)")
            XCTAssertLessThanOrEqual(a.upper, b.lower, "\(a.band) \(a.lower) overlaps \(b.band) \(b.lower)")
        }
    }

    func testAmateurBandsAreContinuous() {
        // Inside each amateur band the segments follow one another without
        // holes, except the 10 kHz between satellites and FM at 29.510.
        let bands = Dictionary(grouping: plan.segments.filter { $0.band.hasSuffix("m") && !$0.band.contains("BC") }, by: \.band)
        for (band, segs) in bands {
            for (a, b) in zip(segs, segs.dropFirst()) where !(a.upper == 29_510_000) {
                XCTAssertEqual(a.upper, b.lower, "hole in \(band) at \(a.upper)")
            }
        }
        XCTAssertEqual(bands["40m"]?.first?.lower, 7_000_000)
        XCTAssertEqual(bands["40m"]?.last?.upper, 7_200_000)
        XCTAssertEqual(bands["20m"]?.last?.upper, 14_350_000)
        XCTAssertEqual(bands["10m"]?.last?.upper, 29_700_000)
    }

    func testKnownSegments() {
        XCTAssertEqual(plan.segment(at: 14_074_000)?.kind, .digital)        // FT8 on 20 m
        XCTAssertEqual(plan.segment(at: 14_100_000)?.kind, .beacon)         // IBP
        XCTAssertEqual(plan.segment(at: 7_020_000)?.kind, .cw)
        XCTAssertEqual(plan.segment(at: 7_150_000)?.kind, .allModes)
        XCTAssertEqual(plan.segment(at: 7_300_000)?.band, "41m BC")
        XCTAssertEqual(plan.segment(at: 5_352_000)?.kind, .cw)              // 60 m half kHz edges
        XCTAssertEqual(plan.segment(at: 27_265_000)?.kind, .cb)
        XCTAssertEqual(plan.segment(at: 29_400_000)?.kind, .satellite)
        XCTAssertNil(plan.segment(at: 8_000_000))
    }

    func testCBChannels() {
        let ch = plan.markers.filter { $0.label.hasPrefix("CB ") }
        XCTAssertEqual(ch.count, 40)
        XCTAssertEqual(ch.first { $0.label == "CB 1" }?.frequency, 26_965_000)
        XCTAssertEqual(ch.first { $0.label == "CB 23" }?.frequency, 27_255_000)
        XCTAssertEqual(ch.first { $0.label == "CB 40" }?.frequency, 27_405_000)
    }

    func testRangeQueries() {
        let segs = plan.segments(from: 7_030_000, to: 7_070_000)
        XCTAssertEqual(segs.first?.lower, 7_000_000)
        XCTAssertEqual(segs.last?.lower, 7_060_000)
        XCTAssertEqual(plan.markers(from: 7_000_000, to: 7_100_000).map(\.label),
                       ["CW QRP", "Digital voice", "SSB QRP"])
    }
}

final class QuickBandTests: XCTestCase {
    func testAmateur() {
        let names = QuickBand.amateur.map(\.name)
        XCTAssertEqual(names, ["HAM 160m", "HAM 80m", "HAM 60m", "HAM 40m", "HAM 30m", "HAM 20m", "HAM 17m",
                               "HAM 15m", "HAM 12m", "HAM 10m", "HAM 6m"])
        XCTAssertEqual(QuickBand.amateur[3].lower, 7_000_000)
        XCTAssertEqual(QuickBand.amateur[3].upper, 7_200_000)
    }

    func testCB() {
        XCTAssertEqual(QuickBand.cb.map(\.name), ["CB", "FREEBAND"])
        XCTAssertEqual(QuickBand.cb[0].lower, 26_965_000)
        XCTAssertEqual(QuickBand.cb[1].upper, 27_905_000)
    }

    func testBroadcast() {
        let names = QuickBand.broadcast.map(\.name)
        XCTAssertEqual(names.first, "BCAST MW")
        XCTAssertTrue(names.contains("BCAST 22m"))
        XCTAssertFalse(names.contains("BCAST LW"))   // below 0.5 MHz
        XCTAssertEqual(QuickBand.broadcast.first { $0.name == "BCAST 22m" }?.lower, 13_570_000)
    }
}
