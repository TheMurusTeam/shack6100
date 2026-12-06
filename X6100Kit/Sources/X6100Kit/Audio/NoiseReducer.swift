/// Noise reduction of what is heard, done in the app (Radio.setNoiseReducer).
/// The apps give their own: the Mac app WDSP's neural NR (the WDSPDenoiser
/// library, GPL), the iPad app another one. The decoders keep getting the
/// original audio.
///
/// `process` and `reset` are called from one queue (the audio receive
/// queue); `reductionDB` can be set from any thread.
public protocol NoiseReducer: AnyObject, Sendable {
    /// Most the noise is lowered, in dB.
    var reductionDB: Double { get set }
    func reset()
    /// Filters `samples` (16 kHz); returns as many samples as it got,
    /// later by the reducer's own delay.
    func process(_ samples: [Int16]) -> [Int16]
}
