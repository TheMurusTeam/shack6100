import Synchronization

// RTTY receive, on the radio's audio stream (16 kHz).
//
// The decision logic follows the radio's own decoder (x6100_gui
// src/rtty.c, LGPL-2.1, Belousov Oleg R1CBU): 16 decisions per bit, a 3 dB
// hysteresis between the mark and space energies, the start bit found from
// a space-after-mark edge in the middle of the window, 5 data bits, stop bit
// checked, ITA2 with LTRS/FIGS and unshift-on-space. Tones: centre ± shift/2,
// mark on the upper tone in USB unless reversed (as on the radio).

/// RTTY parameters, as on the radio (RTTY settings).
public struct RTTYSettings: Equatable, Sendable {
    /// Audio Hz midway between the two tones (rtty_center, default 800).
    public var center: Double
    public var shift: Double
    public var baud: Double
    public var reverse: Bool
    /// Unshift on space: after a space the text is letters again.
    public var unshiftOnSpace: Bool
    /// Squelch threshold in dB of mark/space contrast; 0 = open.
    public var squelch: Double

    public init(center: Double = 800, shift: Double = 170, baud: Double = 45.45,
                reverse: Bool = false, unshiftOnSpace: Bool = true, squelch: Double = 0) {
        self.center = center
        self.shift = shift
        self.baud = baud
        self.reverse = reverse
        self.unshiftOnSpace = unshiftOnSpace
        self.squelch = squelch
    }

    public static let baudRates: [Double] = [45.45, 50, 75, 100]
    public static let shifts: [Double] = [170, 200, 425, 450, 850]

    /// Mark (upper or lower tone) for a radio mode: upper in USB/USB-D,
    /// lower in LSB/LSB-D; reverse swaps them.
    public func markIsUpper(in mode: OperatingMode?) -> Bool {
        let lsb = mode == .lsb || mode == .lsbData
        return lsb == reverse
    }

    public func toneHz(mark: Bool, mode: OperatingMode?) -> Double {
        (mark == markIsUpper(in: mode)) ? center + shift / 2 : center - shift / 2
    }

    /// Receive filter for these settings: centred on the tones, the shift
    /// plus room for the keying sidebands (420 Hz at 170 Hz shift).
    public var filterEdges: FilterEdges {
        let width = shift + max(250, 4 * baud)
        let low = Int((center - width / 2).rounded())
        return FilterEdges(low: max(0, low), high: Int((center + width / 2).rounded()))
    }
}

/// Settings presets of the RTTY panel.
public struct RTTYPreset: Sendable {
    public let name: String
    public let baud: Double
    public let shift: Double
    public let reverse: Bool
    /// Off for stations that do not send FIGS again after a space (DWD):
    /// with it on, their figures after a space come out as letters
    /// ("FR 27. QWZ" instead of "FR 27. 12Z").
    public let unshiftOnSpace: Bool

    public static let all: [RTTYPreset] = [
        RTTYPreset(name: "HAM 45.45 / 170", baud: 45.45, shift: 170, reverse: false, unshiftOnSpace: true),
        RTTYPreset(name: "HAM 75 / 170", baud: 75, shift: 170, reverse: false, unshiftOnSpace: true),
        RTTYPreset(name: "DWD 50 / 450", baud: 50, shift: 450, reverse: true, unshiftOnSpace: false),
    ]

    public func matches(_ s: RTTYSettings) -> Bool {
        s.baud == baud && s.shift == shift && s.reverse == reverse && s.unshiftOnSpace == unshiftOnSpace
    }
}

/// ITA2 (Baudot), as in the radio's decoder. '\0' = nothing to print.
enum Baudot {
    static let letters: [Character] = ["\0", "E", "\n", "A", " ", "S", "I", "U", "\0", "D", "R",
                                       "J", "N", "F", "C", "K", "T", "Z", "L", "W", "H", "Y",
                                       "P", "Q", "O", "B", "G", " ", "M", "X", "V", " "]
    static let figures: [Character] = ["\0", "3", "\n", "-", " ", "\0", "8", "7", "\0", "$", "4",
                                       "'", ",", "!", ":", "(", "5", "\"", ")", "2", "#", "6",
                                       "0", "1", "9", "?", "&", " ", ".", "/", ";", " "]
    static let figs: UInt8 = 0b11011
    static let ltrs: UInt8 = 0b11111
}

/// Decodes RTTY from 16-bit audio. Feed it with `process` from any one
/// thread at a time (the radio's audio queue); text and tuning come out
/// through the callbacks, on that same thread.
public final class RTTYDecoder: Sendable {
    /// Mark and space energies in dB, and whether the squelch is open:
    /// for the tuning indicator. About every symbol / 16.
    public struct Tuning: Sendable, Equatable {
        public var markDB: Float
        public var spaceDB: Float
        public var squelchOpen: Bool
    }

    private struct Tone {
        var phaseRe: Double = 1
        var phaseIm: Double = 0
        var stepRe: Double = 1
        var stepIm: Double = 0
        var ring: [(Double, Double)] = []
        var index = 0
        var sumRe: Double = 0
        var sumIm: Double = 0

        init(hz: Double, sampleRate: Double, window: Int) {
            let w = 2 * Double.pi * hz / sampleRate
            stepRe = rttyCos(w)
            stepIm = -rttySin(w)
            ring = Array(repeating: (0, 0), count: window)
        }

        /// Adds a sample; returns nothing. The running sum over one bit is
        /// the tone's correlation (a matched filter).
        mutating func add(_ x: Double) {
            let re = x * phaseRe, im = x * phaseIm
            let old = ring[index]
            ring[index] = (re, im)
            index = (index + 1) % ring.count
            sumRe += re - old.0
            sumIm += im - old.1
            let r = phaseRe * stepRe - phaseIm * stepIm
            let i = phaseRe * stepIm + phaseIm * stepRe
            phaseRe = r
            phaseIm = i
        }

        mutating func renormalize() {
            let m = (phaseRe * phaseRe + phaseIm * phaseIm).squareRoot()
            if m > 0 { phaseRe /= m; phaseIm /= m }
        }

        var energy: Double { sumRe * sumRe + sumIm * sumIm }
    }

    private enum RX { case idle, start, data, stop }

    private static let symbolLength = 16           // decisions per bit (SYMBOL_LEN)
    private static let threshold: Float = 3        // dB (RTTY_SNR)

    private struct State {
        var settings: RTTYSettings
        var markIsUpper: Bool
        var sampleRate: Double
        var upper: Tone
        var lower: Tone
        var step: Double                 // samples per decision
        var untilDecision: Double
        var samplesSinceNormalize = 0
        var symbols = [UInt8](repeating: 1, count: 16)
        var powers = [Float](repeating: 0, count: 16)
        var current: UInt8 = 1
        var rx = RX.idle
        var counter = 0
        var bits = 0
        var data: UInt8 = 0
        var letters = true
        var contrast: Float = 0          // smoothed |mark − space| dB, for the squelch
        var tuningCounter = 0
    }

    private let state: Mutex<State>
    private let onText: @Sendable (String) -> Void
    private let onTuning: (@Sendable (Tuning) -> Void)?

    public init(settings: RTTYSettings, mode: OperatingMode?, sampleRate: Double = 16_000,
                onText: @escaping @Sendable (String) -> Void,
                onTuning: (@Sendable (Tuning) -> Void)? = nil) {
        self.onText = onText
        self.onTuning = onTuning
        state = Mutex(Self.makeState(settings, markIsUpper: settings.markIsUpper(in: mode), sampleRate: sampleRate))
    }

    private static func makeState(_ s: RTTYSettings, markIsUpper: Bool, sampleRate: Double) -> State {
        let window = max(8, Int((sampleRate / s.baud).rounded()))
        let step = sampleRate / s.baud / Double(symbolLength)
        return State(settings: s, markIsUpper: markIsUpper, sampleRate: sampleRate,
                     upper: Tone(hz: s.center + s.shift / 2, sampleRate: sampleRate, window: window),
                     lower: Tone(hz: s.center - s.shift / 2, sampleRate: sampleRate, window: window),
                     step: step, untilDecision: step)
    }

    /// New settings or radio mode: the decoder starts again from idle.
    public func configure(_ settings: RTTYSettings, mode: OperatingMode?) {
        state.withLock { st in
            let letters = st.letters
            st = Self.makeState(settings, markIsUpper: settings.markIsUpper(in: mode), sampleRate: st.sampleRate)
            st.letters = letters
        }
    }

    public func process(_ samples: [Int16]) {
        var text = ""
        var tunings: [Tuning] = []
        state.withLock { st in
            for v in samples {
                let x = Double(v) / 32768
                st.upper.add(x)
                st.lower.add(x)
                st.samplesSinceNormalize += 1
                if st.samplesSinceNormalize >= 4096 {
                    st.upper.renormalize()
                    st.lower.renormalize()
                    st.samplesSinceNormalize = 0
                }
                st.untilDecision -= 1
                if st.untilDecision <= 0 {
                    st.untilDecision += st.step
                    if let t = Self.decide(&st, text: &text) { tunings.append(t) }
                }
            }
        }
        if !text.isEmpty { onText(text) }
        if let onTuning, let last = tunings.last { onTuning(last) }
    }

    /// One decision (1/16 of a bit): mark or space, then the frame logic.
    private static func decide(_ st: inout State, text: inout String) -> Tuning? {
        let eu = Float(10 * rttyLog10(st.upper.energy + 1e-12))
        let el = Float(10 * rttyLog10(st.lower.energy + 1e-12))
        let markDB = st.markIsUpper ? eu : el
        let spaceDB = st.markIsUpper ? el : eu
        let pwr = markDB - spaceDB

        st.contrast += (abs(pwr) - st.contrast) * 0.02
        let open = st.settings.squelch <= 0 || st.contrast >= Float(st.settings.squelch)

        // Shift in the new decision.
        let n = symbolLength
        for i in 1..<n {
            st.symbols[i - 1] = st.symbols[i]
            st.powers[i - 1] = st.powers[i]
        }
        st.powers[n - 1] = pwr
        var avg: Float = 0
        for i in (n - n / 2)..<n { avg += st.powers[i] }
        avg /= Float(n / 2)
        if st.current == 0, avg > threshold { st.current = 1 }
        else if st.current == 1, avg < -threshold { st.current = 0 }
        st.symbols[n - 1] = st.current

        st.tuningCounter += 1
        var tuning: Tuning?
        if st.tuningCounter >= 4 {
            st.tuningCounter = 0
            tuning = Tuning(markDB: markDB, spaceDB: spaceDB, squelchOpen: open)
        }

        guard open else {
            st.rx = .idle
            return tuning
        }

        let isMark = st.symbols[n / 2] == 1
        switch st.rx {
        case .idle:
            // A mark → space edge with the space half of the window.
            if st.symbols[0] == 1, st.symbols[n - 1] == 0 {
                let ones = st.symbols.reduce(0) { $0 + Int($1) }
                if abs(n / 2 - ones) < 1 {
                    st.rx = .start
                    st.counter = ones
                }
            }
        case .start:
            st.counter -= 1
            if st.counter <= 0 {
                if !isMark {
                    st.rx = .data
                    st.counter = n
                    st.bits = 0
                    st.data = 0
                } else {
                    st.rx = .idle
                }
            }
        case .data:
            st.counter -= 1
            if st.counter <= 0 {
                if isMark { st.data |= 1 << UInt8(st.bits) }
                st.bits += 1
                st.counter = n
            }
            if st.bits == 5 { st.rx = .stop }
        case .stop:
            st.counter -= 1
            if st.counter <= 0 {
                if isMark, let c = character(st.data, &st) { text.append(c) }
                st.rx = .idle
            }
        }
        return tuning
    }

    private static func character(_ code: UInt8, _ st: inout State) -> Character? {
        if code == Baudot.figs { st.letters = false; return nil }
        if code == Baudot.ltrs { st.letters = true; return nil }
        let c = (st.letters ? Baudot.letters : Baudot.figures)[Int(code)]
        if c == " ", st.settings.unshiftOnSpace { st.letters = true }
        return c == "\0" ? nil : c
    }
}

/// RTTY audio for transmit and tests: AFSK with continuous phase,
/// LTRS/FIGS as needed, one start bit, 5 data bits, 1.5 stop bits.
public enum RTTYEncoder {
    /// One Baudot code and what it shows on the receiving side (nil for
    /// LTRS, FIGS and CR).
    public struct Code: Equatable, Sendable {
        public var code: UInt8
        public var echo: Character?
    }

    /// The codes for `text`: upper case; characters ITA2 does not have are
    /// left out; a newline is CR LF.
    /// `unshiftOnSpace`: whether the receiver goes back to letters after a
    /// space, so FIGS must be sent again (true), or not (false, like DWD).
    public static func encode(_ text: String, unshiftOnSpace: Bool = true) -> [Code] {
        var out: [Code] = [Code(code: Baudot.ltrs, echo: nil)]
        var letters = true
        for ch in text.uppercased() {
            if let i = Baudot.letters.firstIndex(of: ch), ch != "\0", ch != " ", ch != "\n" {
                if !letters { out.append(Code(code: Baudot.ltrs, echo: nil)); letters = true }
                out.append(Code(code: UInt8(i), echo: ch))
            } else if ch == " " {
                out.append(Code(code: 4, echo: " "))
                if unshiftOnSpace { letters = true }  // the receiver unshifts on space
            } else if ch == "\n" {
                out.append(Code(code: 8, echo: nil))      // CR
                out.append(Code(code: 2, echo: "\n"))     // LF
            } else if let i = Baudot.figures.firstIndex(of: ch), ch != "\0" {
                if letters { out.append(Code(code: Baudot.figs, echo: nil)); letters = false }
                out.append(Code(code: UInt8(i), echo: ch))
            }
        }
        return out
    }

    public static func codes(for text: String, unshiftOnSpace: Bool = true) -> [UInt8] {
        encode(text, unshiftOnSpace: unshiftOnSpace).map(\.code)
    }

    /// Seconds one character takes: start, 5 data bits, 1.5 stop bits.
    public static func characterTime(baud: Double) -> Double { 7.5 / baud }

    /// 16-bit samples: `idle` seconds of mark first and last.
    public static func samples(_ text: String, settings: RTTYSettings, mode: OperatingMode = .usbData,
                               sampleRate: Double = 16_000, amplitude: Double = 12_000,
                               idle: Double = 0.5, unshiftOnSpace: Bool = true) -> [Int16] {
        samples(codes: codes(for: text, unshiftOnSpace: unshiftOnSpace), settings: settings, mode: mode,
                sampleRate: sampleRate, amplitude: amplitude, lead: idle, tail: idle)
    }

    /// `lead` and `tail`: seconds of mark before and after.
    static func samples(codes: [UInt8], settings: RTTYSettings, mode: OperatingMode,
                        sampleRate: Double, amplitude: Double, lead: Double, tail: Double) -> [Int16] {
        var bits: [(mark: Bool, length: Double)] = [(true, lead * settings.baud)]
        for code in codes {
            bits.append((false, 1))
            for b in 0..<5 { bits.append(((code >> UInt8(b)) & 1 == 1, 1)) }
            bits.append((true, 1.5))
        }
        bits.append((true, tail * settings.baud))
        var out: [Int16] = []
        out.reserveCapacity(Int((Double(codes.count) * 7.5 / settings.baud + lead + tail) * sampleRate) + 16)
        var phase = 0.0
        var carry = 0.0
        for bit in bits {
            let f = settings.toneHz(mark: bit.mark, mode: mode)
            let exact = bit.length * sampleRate / settings.baud + carry
            let count = Int(exact)
            carry = exact - Double(count)
            for _ in 0..<count {
                out.append(Int16(amplitude * rttySin(phase)))
                phase += 2 * Double.pi * f / sampleRate
                if phase > 2 * Double.pi { phase -= 2 * Double.pi }
            }
        }
        return out
    }
}

/// A message ready to transmit: the audio, and what the other station
/// will print, character by character, with the time it is complete
/// (seconds from the start of the audio) — for the echo in the receive
/// window.
public struct RTTYTransmission: Sendable {
    public struct Echo: Equatable, Sendable {
        public var time: Double
        public var character: Character
    }

    public let samples: [Int16]
    public let echo: [Echo]
    public let duration: Double

    /// Mark sent before the first character, for the receivers to lock.
    public static let lead = 0.5
    /// Mark after the last one, before the PTT goes off.
    public static let tail = 0.3

    /// `text` is sent on a line of its own: a newline is added before and
    /// after unless it is there already. `amplitude`: peak, 0…32767.
    public init(text: String, settings: RTTYSettings, mode: OperatingMode,
                sampleRate: Double = 16_000, amplitude: Double = 12_000) {
        var t = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        if !t.hasPrefix("\n") { t = "\n" + t }
        if !t.hasSuffix("\n") { t += "\n" }
        let codes = RTTYEncoder.encode(t, unshiftOnSpace: settings.unshiftOnSpace)
        let perCode = RTTYEncoder.characterTime(baud: settings.baud)
        var echo: [Echo] = []
        for (i, c) in codes.enumerated() {
            if let ch = c.echo { echo.append(Echo(time: Self.lead + Double(i + 1) * perCode, character: ch)) }
        }
        self.echo = echo
        let audio = RTTYEncoder.samples(codes: codes.map(\.code), settings: settings, mode: mode,
                                        sampleRate: sampleRate, amplitude: amplitude,
                                        lead: Self.lead, tail: Self.tail)
        samples = audio
        duration = Double(audio.count) / sampleRate
    }

    /// What the receiving side prints, all of it.
    public var text: String { String(echo.map(\.character)) }
}

#if canImport(Darwin)
import Darwin
func rttySin(_ x: Double) -> Double { Darwin.sin(x) }
func rttyCos(_ x: Double) -> Double { Darwin.cos(x) }
func rttyLog10(_ x: Double) -> Double { Darwin.log10(x) }
#elseif canImport(Glibc)
import Glibc
func rttySin(_ x: Double) -> Double { Glibc.sin(x) }
func rttyCos(_ x: Double) -> Double { Glibc.cos(x) }
func rttyLog10(_ x: Double) -> Double { Glibc.log10(x) }
#endif
