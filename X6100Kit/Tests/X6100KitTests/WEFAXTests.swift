import Synchronization
import XCTest
@testable import X6100Kit

final class WEFAXTests: XCTestCase {
    /// A tone keeps its frequency through 16 → 12 kHz.
    func testResamplerKeepsFrequency() {
        var r = Resampler(from: 16_000, to: 12_000)
        XCTAssertEqual(r.up, 3)
        XCTAssertEqual(r.down, 4)
        let n = 16_000
        let x = (0 ..< n).map { Float(sin(2 * Double.pi * 1500 * Double($0) / 16_000)) * 0.5 }
        let y = r.process(x)
        XCTAssertEqual(y.count, 12_000, accuracy: 2)
        // Zero crossings over the last 0.5 s: 1500 Hz.
        let tail = Array(y.suffix(6000))
        var crossings = 0
        for i in 1 ..< tail.count where (tail[i - 1] < 0) != (tail[i] < 0) { crossings += 1 }
        XCTAssertEqual(Double(crossings) / 2 / 0.5, 1500, accuracy: 5)
        // Amplitude kept.
        XCTAssertEqual(Double(tail.map(abs).max() ?? 0), 0.5, accuracy: 0.02)
    }

    func testStations() {
        let text = """
        # comment
        S|GERMANY|Hamburg|DDH3/DDK6|3855.0:DDH3 7880.0:DDK3 13882.5:DDK6|
        G|3855.0 7880.0 13882.5
        E|0430|SURFACE ANALYSIS
        S|CANADA|Iqaluit|VFF|3253.0 7710.0|Operating only in summer
        """
        let f = WEFAXStations.parse(text)
        XCTAssertEqual(f.count, 5)
        XCTAssertEqual(f[1].call, "DDK3")
        XCTAssertEqual(f[1].hz, 7_880_000)
        XCTAssertEqual(f[2].hz, 13_882_500)
        XCTAssertEqual(f[3].call, "VFF")
        XCTAssertEqual(f[3].note, "Operating only in summer")
        XCTAssertEqual(f[0].stationKey, "GERMANY|Hamburg")
        XCTAssertEqual(WEFAX.dialHz(station: 7_880_000), 7_878_500)
    }

    func testSchedule() {
        let text = """
        S|GERMANY|Hamburg|DDH3/DDK6|3855.0:DDH3 7880.0:DDK3 13882.5:DDK6|
        G|3855.0 7880.0 13882.5
        E|1050|SURFACE ANALYSIS
        E|0430|EARLY CHART
        G|7880.0
        E|1050|SURFACE ANALYSIS
        E|2300|ONLY ON 7880
        S|UK|Northwood|GYA|2618.5 4610.0|
        G|2618.5
        E|0000|MIDNIGHT
        """
        let f = WEFAXStations.parse(text)
        XCTAssertEqual(f.count, 5)
        // 3855: the first group only, by time.
        XCTAssertEqual(f[0].schedule.map(\.time), ["04:30", "10:50"])
        // 7880: both groups, the 10:50 broadcast once.
        XCTAssertEqual(f[1].schedule.map(\.text), ["EARLY CHART", "SURFACE ANALYSIS", "ONLY ON 7880"])
        XCTAssertEqual(f[3].schedule.count, 1)
        XCTAssertEqual(f[4].schedule.count, 0)

        let s = f[1].schedule
        XCTAssertEqual(WEFAXBroadcast.next(in: s, now: 600), 1)        // 10:00 → 10:50
        XCTAssertEqual(WEFAXBroadcast.next(in: s, now: 23 * 60 + 30), 0) // round midnight
        XCTAssertEqual(s[0].wait(now: 23 * 60 + 30), 300)
        XCTAssertEqual(WEFAXBroadcast.waitText(0), "now")
        XCTAssertEqual(WEFAXBroadcast.waitText(12), "in 12 min")
        XCTAssertEqual(WEFAXBroadcast.waitText(65), "in 1h05")
    }

    func testTiltUnits() {
        // 1000 units: 750/1809 of a pixel per row.
        XCTAssertEqual(WEFAX.tiltShift(row: 1809, tilt: 1000), 750)
        XCTAssertEqual(WEFAX.tiltShift(row: 100, tilt: 0), 0)
        // A slant of -0.1 px/row is Tilt +240.
        XCTAssertEqual(WEFAX.tilt(slant: -0.1), 240)
        XCTAssertEqual(WEFAX.tilt(slant: 1), -400)
    }

    /// A broadcast as the firmware's test generator makes it (wefax_gen.c),
    /// at the radio's 16 kHz: start tone, phasing, a picture, stop tone.
    /// Auto RX confirms it, gives its rows and hears the stop.
    func testAutoRX() {
        let rate = 16_000.0
        let line = 0.5
        let rows = 40
        let tStart = 5.0, tPhase = tStart + 30 * line, tPic = tPhase + Double(rows) * line
        let tStop = tPic + 5, tEnd = tStop + 6
        func gray(_ t: Double) -> Double {
            if t < tStart { return (t * 300).truncatingRemainder(dividingBy: 1) < 0.5 ? 0 : 255 }
            if t < tPhase { return ((t - tStart).truncatingRemainder(dividingBy: line) / line) >= 0.95 ? 255 : 0 }
            if t < tPic {
                // Left half white, right half black.
                let x = (t - tPhase).truncatingRemainder(dividingBy: line) / line
                return x < 0.5 ? 255 : 0
            }
            if t < tStop { return (t * 450).truncatingRemainder(dividingBy: 1) < 0.5 ? 0 : 255 }
            return 0
        }
        var phase = 0.0
        var audio: [Int16] = []
        audio.reserveCapacity(Int(tEnd * rate))
        for i in 0 ..< Int(tEnd * rate) {
            let t = Double(i) / rate
            let f = Double(WEFAX.blackHz) + Double(WEFAX.shiftHz) * gray(t) / 255
            phase += 2 * .pi * f / rate
            audio.append(Int16(sin(phase) * 12_000))
        }

        let got = Mutex<[[UInt8]]>([])
        let rx = WEFAXReceiver { r in got.withLock { $0 += r } }
        rx.denoise = true
        rx.mode = .auto
        var confirmed = false, stopped = false
        var i = 0
        while i < audio.count {
            rx.process(Array(audio[i ..< min(i + 320, audio.count)]))
            i += 320
            let s = rx.status
            if s.faxConfirmed { confirmed = true }
            if s.stopDetected { stopped = true }
        }
        XCTAssertTrue(confirmed, "fax not confirmed")
        XCTAssertTrue(stopped, "stop tone not heard")
        let decoded = got.withLock { $0 }
        XCTAssertGreaterThan(decoded.count, rows / 2, "too few rows: \(decoded.count)")
        // Picture rows: about half white, one black/white edge pair.
        let picture = decoded.filter { r in
            let white = r.filter { $0 > 128 }.count
            return white > WEFAX.width / 3 && white < WEFAX.width * 2 / 3
        }
        XCTAssertGreaterThan(picture.count, rows / 2, "picture rows: \(picture.count) of \(decoded.count)")
    }
}
