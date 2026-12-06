import Synchronization
import XCTest
@testable import X6100Kit

/// sstv_robot36.wav: a Robot 36 picture made by the firmware's encoder
/// (8 colour bars on the top half: white, yellow, cyan, green, magenta,
/// red, blue, black; a gradient below), 1.5 s of silence around it, some
/// noise, resampled to the radio's 16 kHz.
final class SSTVTests: XCTestCase {
    private func recording() throws -> [Int16] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sstv_robot36", withExtension: "wav"))
        let data = try Data(contentsOf: url)
        // 44-byte header, 16-bit mono.
        return data.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    private final class Log: @unchecked Sendable {
        let events = Mutex<[SSTVEvent]>([])
        let done = DispatchSemaphore(value: 0)
    }

    private func run(_ samples: [Int16], start: (SSTVReceiver) -> Void, finishes: Int = 1) -> [SSTVEvent] {
        let log = Log()
        let rx = SSTVReceiver { e in
            log.events.withLock { $0.append(e) }
            if case .finished = e { log.done.signal() }
        }
        start(rx)
        var i = 0
        while i < samples.count {
            rx.process(Array(samples[i ..< min(i + 320, samples.count)]))
            i += 320
        }
        // Silence after, so the captures reach their length.
        for _ in 0 ..< 400 { rx.process([Int16](repeating: 0, count: 320)) }
        for _ in 0 ..< finishes { _ = log.done.wait(timeout: .now() + 60) }
        return log.events.withLock { $0 }
    }

    /// The picture matches the bars it was made of.
    private func checkBars(_ image: SSTVImage, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(image.width, 320, file: file, line: line)
        XCTAssertEqual(image.height, 240, file: file, line: line)
        let expected: [(Int, Int, Int)] = [(255, 255, 255), (255, 255, 0), (0, 255, 255), (0, 255, 0),
                                           (255, 0, 255), (255, 0, 0), (0, 0, 255), (0, 0, 0)]
        for (i, c) in expected.enumerated() {
            // The middle of the bar, a quarter of the way down.
            let x = i * 40 + 20, y = 60
            let p = (y * image.width + x) * 3
            let got = (Int(image.rgb[p]), Int(image.rgb[p + 1]), Int(image.rgb[p + 2]))
            XCTAssertEqual(Double(got.0), Double(c.0), accuracy: 60, "bar \(i) R", file: file, line: line)
            XCTAssertEqual(Double(got.1), Double(c.1), accuracy: 60, "bar \(i) G", file: file, line: line)
            XCTAssertEqual(Double(got.2), Double(c.2), accuracy: 60, "bar \(i) B", file: file, line: line)
        }
    }

    func testAutoRX() throws {
        let events = run(try recording(), start: { $0.startAuto() })
        var started: SSTVMode?, rows = 0, image: SSTVImage?
        for e in events {
            switch e {
            case .started(_, let m, _): started = m
            case .rows(_, let r): rows += r.count
            case .finished(_, let i): image = i
            default: break
            }
        }
        XCTAssertEqual(started?.name, "Robot 36")
        XCTAssertGreaterThan(rows, 200, "progressive rows")
        let img = try XCTUnwrap(image)
        XCTAssertGreaterThan(img.rows, 230)
        checkBars(img)
    }

    func testManualAutodetect() throws {
        // Without its VIS (silence in its place): a VIS would hand over to Auto RX.
        var samples = try recording()
        for i in 16_000 * 3 / 2 - 1600 ..< 16_000 * 3 / 2 + 16_000 * 91 / 100 + 800 { samples[i] = 0 }
        let events = run(samples, start: { $0.startManual(mode: nil) })
        var started: SSTVMode?, image: SSTVImage?
        for e in events {
            if case .started(_, let m, _) = e { started = m }
            if case .finished(_, let i) = e { image = i }
        }
        XCTAssertEqual(started?.name, "Robot 36")
        checkBars(try XCTUnwrap(image))
    }

    /// Manual RX, then a VIS: Auto RX takes over (as the radio) and the
    /// picture comes from its VIS; Discard garbage on, a good picture stays.
    func testManualHandsOverToAuto() throws {
        let box = Mutex<SSTVReceiver?>(nil)
        let events = run(try recording(), start: {
            $0.discardGarbage = true
            $0.startManual(mode: nil)
            box.withLock { [rx = $0] in $0 = rx }
        })
        var started: SSTVMode?, image: SSTVImage?
        for e in events {
            if case .started(_, let m, _) = e { started = m }
            if case .finished(_, let i) = e { image = i }
        }
        XCTAssertEqual(started?.name, "Robot 36")
        XCTAssertEqual(box.withLock { $0?.mode }, .auto)
        let img = try XCTUnwrap(image)
        checkBars(img)
        XCTAssertFalse(img.isGarbage)
        XCTAssertLessThan(img.garbageProbability ?? 1, SSTV.garbageThreshold)
    }

    /// The first picture cut 15 s in by a second one: Restart, split, both
    /// decoded (the old one as far as it got).
    func testRestart() throws {
        let a = try recording()
        let cut = 16_000 * (3 / 2) + 16_000 * 15
        let samples = Array(a[0 ..< cut]) + a
        let events = run(samples, start: { $0.startAuto() }, finishes: 2)
        var restarted = false
        var finished: [SSTVImage?] = []
        for e in events {
            if case .restarted(_, _, let m) = e {
                restarted = true
                XCTAssertEqual(m.name, "Robot 36")
            }
            if case .finished(_, let i) = e { finished.append(i) }
        }
        XCTAssertTrue(restarted, "restart not seen")
        XCTAssertEqual(finished.count, 2)
        if let last = finished.last, let img = last { checkBars(img) } else { XCTFail("new picture not decoded") }
    }

    /// Split, then Discard Old / Discard New: one picture only is decoded,
    /// the kept one; a discard of a picture no longer coming in changes
    /// nothing in the receiver.
    func testDiscard() throws {
        let a = try recording()
        let cut = 16_000 * (3 / 2) + 16_000 * 15
        let samples = Array(a[0 ..< cut]) + a
        for dropOld in [true, false] {
            let log = Log()
            let ids = Mutex<(old: Int, new: Int)?>(nil)
            let rx = SSTVReceiver { e in
                log.events.withLock { $0.append(e) }
                if case .restarted(let o, let n, _) = e { ids.withLock { $0 = (o, n) } }
                if case .finished = e { log.done.signal() }
            }
            rx.startAuto()
            var i = 0, discarded = false
            while i < samples.count {
                rx.process(Array(samples[i ..< min(i + 320, samples.count)]))
                i += 320
                if !discarded, rx.isSplit, let pair = ids.withLock({ $0 }) {
                    rx.discard(id: 999)                         // not a picture: nothing happens
                    rx.discard(id: dropOld ? pair.old : pair.new)
                    discarded = true
                }
            }
            for _ in 0 ..< 400 { rx.process([Int16](repeating: 0, count: 320)) }
            _ = log.done.wait(timeout: .now() + 60)
            Thread.sleep(forTimeInterval: 0.5)
            let events = log.events.withLock { $0 }
            let pair = try XCTUnwrap(ids.withLock { $0 })
            let finished = events.compactMap { e -> Int? in if case .finished(let id, _) = e { return id } else { return nil } }
            XCTAssertEqual(finished, [dropOld ? pair.new : pair.old], dropOld ? "discard old" : "discard new")
        }
    }

    /// The bars picture, made here (320 × 240).
    private func bars(height: Int = 240) -> [UInt8] {
        let colours: [(UInt8, UInt8, UInt8)] = [(255, 255, 255), (255, 255, 0), (0, 255, 255), (0, 255, 0),
                                                (255, 0, 255), (255, 0, 0), (0, 0, 255), (0, 0, 0)]
        var rgb = [UInt8](repeating: 128, count: 320 * height * 3)
        for y in 0 ..< height / 2 {
            for x in 0 ..< 320 {
                let c = colours[x / 40]
                let p = (y * 320 + x) * 3
                rgb[p] = c.0; rgb[p + 1] = c.1; rgb[p + 2] = c.2
            }
        }
        return rgb
    }

    /// The encoder's audio, at 16 kHz, back through the receiver.
    func testEncodeLoopback() throws {
        for name in ["Robot 36", "Martin M2", "Scottie S2"] {
            let mode = try XCTUnwrap(SSTVMode.transmit.first { $0.name == name })
            let audio = try XCTUnwrap(SSTVEncoder.encode(rgb: bars(), width: 320, height: 240, mode: mode))
            XCTAssertEqual(Double(audio.count) / 16_000, SSTVEncoder.seconds(mode), accuracy: 1.5, name)
            XCTAssertLessThanOrEqual(audio.map { abs(Int($0)) }.max() ?? 0, 24_576)
            let silence = [Int16](repeating: 0, count: 16_000)
            let events = run(silence + audio, start: { $0.startAuto() })
            var started: SSTVMode?, image: SSTVImage?
            for e in events {
                if case .started(_, let m, _) = e { started = m }
                if case .finished(_, let i) = e { image = i }
            }
            XCTAssertEqual(started?.name, name)
            let img = try XCTUnwrap(image, name)
            // Bars only (the picture is 256 rows in Martin/Scottie).
            XCTAssertEqual(img.width, 320)
            let p = (60 * 320 + 60) * 3     // the yellow bar
            XCTAssertGreaterThan(Int(img.rgb[p]), 180, name)
            XCTAssertGreaterThan(Int(img.rgb[p + 1]), 180, name)
            XCTAssertLessThan(Int(img.rgb[p + 2]), 90, name)
        }
        XCTAssertNil(SSTVEncoder.encode(rgb: [], width: 0, height: 0, mode: SSTVMode.transmit[0]))
    }

    /// Halt in the middle of a picture: decoded as far as it got, Auto RX
    /// goes on and takes the next picture.
    func testHalt() throws {
        let a = try recording()
        let log = Log()
        let rx = SSTVReceiver { e in
            log.events.withLock { $0.append(e) }
            if case .finished = e { log.done.signal() }
        }
        rx.startAuto()
        func feed(_ s: [Int16]) {
            var i = 0
            while i < s.count {
                rx.process(Array(s[i ..< min(i + 320, s.count)]))
                i += 320
            }
        }
        feed(Array(a[0 ..< 16_000 * 20]))
        XCTAssertTrue(rx.isReceivingPicture)
        rx.haltPicture()
        XCTAssertEqual(log.done.wait(timeout: .now() + 30), .success)
        XCTAssertEqual(rx.mode, .auto)
        XCTAssertFalse(rx.isReceivingPicture)
        feed(a)
        feed([Int16](repeating: 0, count: 16_000 * 4))
        XCTAssertEqual(log.done.wait(timeout: .now() + 60), .success)
        let images = log.events.withLock { $0 }.compactMap { e -> SSTVImage?? in
            if case .finished(_, let i) = e { return i }
            return nil
        }
        XCTAssertEqual(images.count, 2)
        if let first = images.first, let img = first { XCTAssertLessThan(img.rows, 200, "the halted one is partial") }
        if let last = images.last, let img = last { checkBars(img) } else { XCTFail("second picture missing") }
    }

    func testModes() {
        XCTAssertEqual(SSTVMode.transmit.map(\.name),
                       ["Robot 8", "Robot 36", "Robot 72", "Martin M1", "Martin M2", "Scottie S1", "Scottie S2"])
        XCTAssertEqual(SSTVMode.transmit[0].width, 160)
        XCTAssertEqual(SSTVMode.transmit[1].height, 240)
        XCTAssertEqual(SSTVMode.transmit[4].height, 256)
    }

    /// The quality bars: a smooth picture scores well, noise badly; a band
    /// every 16 rows, the mean from the second band.
    func testQualityBars() {
        let w = 320, h = 240
        var smooth = [UInt8](repeating: 0, count: w * h * 3)
        var noise = smooth
        var g = SystemRandomNumberGenerator()
        for y in 0 ..< h {
            for x in 0 ..< w {
                let i = (y * w + x) * 3
                smooth[i] = UInt8(60 + x * 120 / w)
                smooth[i + 1] = UInt8(70 + y * 100 / h)
                smooth[i + 2] = UInt8(90 + (x + y) % 40)
                for c in 0 ..< 3 { noise[i + c] = UInt8.random(in: 0 ... 255, using: &g) }
            }
        }
        var q = SSTVQuality(width: w, height: h)
        XCTAssertEqual(q.bandCount, 15)
        XCTAssertFalse(q.update(rgb: smooth, rowsDrawn: 15))
        XCTAssertNil(q.mean)
        XCTAssertTrue(q.update(rgb: smooth, rowsDrawn: 16))
        XCTAssertNil(q.mean)
        q.update(rgb: smooth, rowsDrawn: h)
        XCTAssertEqual(q.bands.count, 15)
        var n = SSTVQuality(width: w, height: h)
        n.update(rgb: noise, rowsDrawn: h)
        print("SSTV quality: smooth \(q.mean ?? -1) %, noise \(n.mean ?? -1) %")
        XCTAssertGreaterThan(q.mean ?? 0, 70)
        XCTAssertLessThan(n.mean ?? 100, 30)
        XCTAssertLessThan(SSTVQuality.garbageProbability(rgb: smooth, width: w, height: h) ?? 1, 0.5)
        XCTAssertGreaterThan(SSTVQuality.garbageProbability(rgb: noise, width: w, height: h) ?? 0, 0.8)
    }
}
