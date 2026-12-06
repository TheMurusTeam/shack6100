import CWLib
import Foundation

/// CW reception with the 1KO125 firmware's decoder (CWLib): the receive
/// audio (16 kHz from the radio) brought down to the decoder's 4 kHz; the
/// text as it is decoded, the measured speed and the tone it follows.
/// `process` runs on the audio queue; `onText` and `onSignal` come on it.
public final class CWReceiver: @unchecked Sendable {
    public static let defaultThreshold: Float = 8          // dB, the radio's default
    public static let thresholdRange: ClosedRange<Float> = 5...30

    private let lock = NSLock()
    private var rx: OpaquePointer?
    private var resampler: Resampler
    private let onText: @Sendable (String) -> Void
    private let onSignal: @Sendable (Bool) -> Void

    public init(sampleRate: Int = 16_000, onText: @escaping @Sendable (String) -> Void,
                onSignal: @escaping @Sendable (Bool) -> Void = { _ in }) {
        self.onText = onText
        self.onSignal = onSignal
        resampler = Resampler(from: sampleRate, to: Int(cwlib_sample_rate()))
        let me = Unmanaged.passUnretained(self).toOpaque()
        rx = cwlib_create({ text, user in
            guard let text, let user else { return }
            Unmanaged<CWReceiver>.fromOpaque(user).takeUnretainedValue().onText(String(cString: text))
        }, { on, user in
            guard let user else { return }
            Unmanaged<CWReceiver>.fromOpaque(user).takeUnretainedValue().onSignal(on != 0)
        }, me)
        cwlib_set_threshold(rx, Self.defaultThreshold)
    }

    deinit {
        cwlib_destroy(rx)
    }

    public func process(_ samples: [Int16]) {
        lock.lock()
        defer { lock.unlock() }
        let x = resampler.process(samples)
        guard !x.isEmpty else { return }
        x.withUnsafeBufferPointer { cwlib_process(rx, $0.baseAddress, $0.count) }
    }

    /// Words per minute measured, 0 before there is a signal.
    public var wpm: Float {
        lock.lock()
        defer { lock.unlock() }
        return cwlib_wpm(rx)
    }

    /// The tone the decoder follows (audio Hz).
    public var tone: Float {
        lock.lock()
        defer { lock.unlock() }
        return cwlib_tone(rx)
    }

    /// dB over the noise needed to key (5…30).
    public func setThreshold(_ db: Float) {
        lock.lock()
        defer { lock.unlock() }
        cwlib_set_threshold(rx, min(max(db, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound))
    }

    /// Where the decoder looks for the tone: the CW filter's edges (audio Hz).
    public func setBand(low: Float, high: Float) {
        lock.lock()
        defer { lock.unlock() }
        cwlib_set_band(rx, max(low, 100), min(max(high, low + 100), 1900))
    }
}

/// Morse for tests and, later, sending.
public enum Morse {
    public static let codes: [Character: String] = [
        "A": ".-", "B": "-...", "C": "-.-.", "D": "-..", "E": ".", "F": "..-.", "G": "--.", "H": "....",
        "I": "..", "J": ".---", "K": "-.-", "L": ".-..", "M": "--", "N": "-.", "O": "---", "P": ".--.",
        "Q": "--.-", "R": ".-.", "S": "...", "T": "-", "U": "..-", "V": "...-", "W": ".--", "X": "-..-",
        "Y": "-.--", "Z": "--..", "0": "-----", "1": ".----", "2": "..---", "3": "...--", "4": "....-",
        "5": ".....", "6": "-....", "7": "--...", "8": "---..", "9": "----.", "/": "-..-.", "?": "..--..",
        ".": ".-.-.-", ",": "--..--", "=": "-...-",
    ]

    /// Keyed audio: `text` at `wpm` (PARIS), a `tone` Hz sine with 5 ms
    /// edges.
    public static func audio(_ text: String, wpm: Double, tone: Double, sampleRate: Int, amplitude: Float = 0.5) -> [Float] {
        let dot = 1.2 / wpm
        var keying: [(Bool, Double)] = []
        for (wi, word) in text.uppercased().split(separator: " ").enumerated() {
            if wi > 0 { keying.append((false, 7 * dot)) }
            for (ci, ch) in word.enumerated() {
                if ci > 0 { keying.append((false, 3 * dot)) }
                guard let code = codes[ch] else { continue }
                for (ei, e) in code.enumerated() {
                    if ei > 0 { keying.append((false, dot)) }
                    keying.append((true, e == "." ? dot : 3 * dot))
                }
            }
        }
        var out: [Float] = []
        let rate = Double(sampleRate), edge = 0.005 * rate
        var phase = 0.0
        for (on, seconds) in keying {
            let n = Int(seconds * rate)
            for i in 0..<n {
                var a: Float = 0
                if on {
                    let ramp = min(Double(i), Double(n - 1 - i), edge) / edge
                    a = amplitude * Float(0.5 - 0.5 * cos(Double.pi * ramp))
                }
                out.append(a * Float(sin(phase)))
                phase += 2 * Double.pi * tone / rate
            }
        }
        return out
    }
}
