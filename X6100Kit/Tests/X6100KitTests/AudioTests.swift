import XCTest
import Foundation
@testable import X6100Kit

final class AudioTests: XCTestCase {
    private func read(_ b: AudioJitterBuffer, _ n: Int) -> [Float] {
        var out = [Float](repeating: -1, count: n)
        out.withUnsafeMutableBufferPointer { b.read(into: $0.baseAddress!, count: n) }
        return out
    }

    func testPrimesBeforePlaying() {
        let b = AudioJitterBuffer(sampleRate: 1000, targetLatency: 0.1, maxLatency: 0.5)  // target 100
        b.write([Int16](repeating: 16384, count: 50))
        XCTAssertEqual(read(b, 10), [Float](repeating: 0, count: 10))      // not primed yet
        b.write([Int16](repeating: 16384, count: 50))
        XCTAssertEqual(read(b, 10), [Float](repeating: 0.5, count: 10))
        XCTAssertEqual(b.statistics.buffered, 90)
    }

    func testUnderrunPlaysSilenceAndReprimes() {
        let b = AudioJitterBuffer(sampleRate: 1000, targetLatency: 0.01, maxLatency: 0.5)  // target 10
        b.write([Int16](repeating: 32767, count: 12))
        let out = read(b, 20)
        XCTAssertEqual(out.prefix(12).filter { $0 > 0.99 }.count, 12)
        XCTAssertEqual(Array(out.suffix(8)), [Float](repeating: 0, count: 8))
        XCTAssertEqual(b.statistics.underruns, 1)
        b.write([Int16](repeating: 32767, count: 5))
        XCTAssertEqual(read(b, 5), [Float](repeating: 0, count: 5))        // waiting for target again
    }

    func testOverflowCutsBackToTarget() {
        let b = AudioJitterBuffer(sampleRate: 1000, targetLatency: 0.1, maxLatency: 0.3)  // 100 / 300
        b.write([Int16](repeating: 1, count: 301))
        XCTAssertEqual(b.statistics.buffered, 100)
        XCTAssertEqual(b.statistics.overflows, 1)
    }

    func testReceiverFillsLostAndDropsLate() {
        let b = AudioJitterBuffer(sampleRate: 1000, targetLatency: 0.001, maxLatency: 5)
        let r = AudioReceiver(buffer: b)
        r.declipper.isEnabled = false
        r.receive([Int16](repeating: 100, count: 10), sequence: 0)
        r.receive([Int16](repeating: 100, count: 10), sequence: 2)   // 1 lost -> 10 zeros
        r.receive([Int16](repeating: 100, count: 10), sequence: 1)   // late -> dropped
        r.drainPlayback()
        XCTAssertEqual(r.statistics.lost, 1)
        XCTAssertEqual(r.statistics.late, 1)
        XCTAssertEqual(b.statistics.buffered, 30)
        let out = read(b, 30)
        XCTAssertEqual(Array(out[10..<20]), [Float](repeating: 0, count: 10))
        XCTAssertTrue(out[20] > 0)
    }

    func testReceiverHandlesStreamRestartAndWrap() {
        let b = AudioJitterBuffer(sampleRate: 1000, targetLatency: 0.001, maxLatency: 5)
        let r = AudioReceiver(buffer: b)
        r.declipper.isEnabled = false
        r.receive([1], sequence: 5000)
        r.receive([1], sequence: 0)          // firmware restarted its counter
        r.receive([1], sequence: 1)
        r.drainPlayback()
        XCTAssertEqual(r.statistics.late, 0)
        XCTAssertEqual(b.statistics.buffered, 3)
        r.receive([1], sequence: 0xFFFF)     // far behind again -> restart
        r.receive([1], sequence: 0)          // wraps
        XCTAssertEqual(r.statistics.lost, 0)
    }

    func testAudioPacketParsing() throws {
        // audio_packet_t as built by the firmware: ident 0x0080, sendseq BE, datalen BE, LE samples.
        var w = ByteWriter(size: 0x18 + 4)
        w.header(type: 0, seq: 0, sentID: 1, receivedID: 2)
        w.u16le(0x10, 0x0080)
        w.u16be(0x12, 0x0102)
        w.u16be(0x16, 4)
        w.put(0x18, [0x34, 0x12, 0x00, 0x80], max: 4)
        let p = try XCTUnwrap(LANPacket.audioPayload(w.bytes))
        XCTAssertEqual(p.sequence, 0x0102)
        XCTAssertEqual(p.samples, [0x1234, Int16.min])
        XCTAssertNil(LANPacket.audioPayload(LANPacket.control(type: 4, seq: 0, sentID: 1, receivedID: 2)))
    }
}

final class AFTests: XCTestCase {
    private func tone(_ hz: Double, amplitude: Float, count: Int, rate: Double = 16_000, phase: Double = 0) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * .pi * hz * Double($0) / rate + phase)) }
    }

    func testFFTFindsTone() {
        let fft = FFT(size: 1024)
        var re = (0..<1024).map { Float(sin(2 * Double.pi * 64 * Double($0) / 1024)) }
        var im = [Float](repeating: 0, count: 1024)
        fft.forward(&re, &im)
        let mags = (0..<512).map { re[$0] * re[$0] + im[$0] * im[$0] }
        XCTAssertEqual(mags.firstIndex(of: mags.max()!), 64)
    }

    func testAxisTopFollowsFilterLikeTheRadio() {
        let a = AFAnalyzer()
        XCTAssertEqual(a.axisTop(for: AFPassband(low: 50, high: 2750)), 3000)
        XCTAssertEqual(a.axisTop(for: AFPassband(low: 50, high: 3650)), 4000)
        XCTAssertEqual(a.axisTop(for: AFPassband(low: 0, high: 5000)), 5000)
        XCTAssertEqual(a.axisTop(for: AFPassband(low: 0, high: 9000)), 8000)     // Nyquist at 16 kHz
        XCTAssertEqual(AFPassband(FilterEdges(low: 100, high: 2500)), AFPassband(low: 100, high: 2500))
        XCTAssertEqual(AFPassband(nil), AFPassband(low: 0, high: 3000))
    }

    func testAxisLabelsLikeTheRadio() {
        XCTAssertEqual(AFAxis.labels(top: 3000).map(\.text), ["0.5", "1k", "1.5", "2k", "2.5", "3k"])
        XCTAssertEqual(AFAxis.labels(top: 4000).map(\.text), ["1k", "2k", "3k", "4k"])
        XCTAssertEqual(AFAxis.ticks(top: 3000).count, 6)
    }

    func testSpectrumPutsToneOnTopAndNoiseAtBottom() {
        let a = AFAnalyzer()
        var noise = SystemRandomNumberGenerator()
        let audio = zip(tone(1000, amplitude: 0.3, count: 2048),
                        (0..<2048).map { _ in Float.random(in: -0.01...0.01, using: &noise) }).map { $0 + $1 }
        let s = a.spectrum(audio, passband: AFPassband(low: 50, high: 2750), width: 301)   // 10 Hz per point
        XCTAssertGreaterThan(s[100], 0.9)                  // 1000 Hz
        let quiet = s[200...280].reduce(0, +) / 81         // 2–2.8 kHz
        XCTAssertLessThan(quiet, 0.35)
    }

    func testOscilloscopeTriggersOnRisingZeroCrossing() {
        let a = AFAnalyzer()
        // 500 Hz with a random phase: the trace must always start rising at 0.
        for phase in [0.3, 1.7, 2.9, 4.4] {
            let audio = tone(500, amplitude: 0.5, count: 2048, phase: phase)
            let o = a.oscilloscope(audio, width: 200)
            // First sample at or after the crossing: at most one sample step (~0.18 here).
            XCTAssertGreaterThanOrEqual(o[0], 0, "phase \(phase)")
            XCTAssertLessThan(o[0], 0.2, "phase \(phase)")
            XCTAssertGreaterThan(o[3], o[0], "phase \(phase)")
            XCTAssertEqual(o.max()!, 0.9, accuracy: 0.05)   // auto gain: peak at 0.9
        }
    }

    func testSilenceStaysFlat() {
        let a = AFAnalyzer()
        let o = a.oscilloscope(tone(500, amplitude: 0.001, count: 2048), width: 100)
        XCTAssertLessThan(o.map { abs($0) }.max()!, 0.1)   // not blown up to full height
    }

    func testLatestPlayed() {
        let b = AudioJitterBuffer(sampleRate: 1000, targetLatency: 0.001, maxLatency: 5)
        b.write((1...20).map { Int16($0 * 1000) })
        var out = [Float](repeating: 0, count: 20)
        out.withUnsafeMutableBufferPointer { b.read(into: $0.baseAddress!, count: 20) }
        let last = b.latestPlayed(5)
        XCTAssertEqual(last.count, 5)
        XCTAssertEqual(last.last!, Float(20_000) / 32768, accuracy: 1e-6)
        XCTAssertEqual(last.first!, Float(16_000) / 32768, accuracy: 1e-6)
    }

    func testFilterWidthCodes() {
        XCTAssertEqual(FilterWidth.hertz(code: 31, mode: .usb), 2700)
        XCTAssertEqual(FilterWidth.hertz(code: 9, mode: .cw), 500)
        XCTAssertEqual(FilterWidth.hertz(code: 29, mode: .am), 6000)
        let reply = CIVFrame(to: 0xE0, from: 0xA4, command: 0x1A, payload: [0x03, 0x31])
        XCTAssertEqual(CIVEvent(frame: reply), .filterWidthCode(31))
    }
}
