/// The transmit meters, as the radio shows them (7E 04, 1KO125).
public struct TXMeter: Equatable, Sendable {
    /// The radio is transmitting (whoever keyed it).
    public var isTransmitting: Bool
    /// Output power in watts.
    public var power: Double
    /// SWR (1.0 = matched); 0 before any measure.
    public var swr: Double
    /// ALC 0…10 as on the radio's display.
    public var alc: Double

    public init(isTransmitting: Bool, power: Double, swr: Double, alc: Double) {
        self.isTransmitting = isTransmitting
        self.power = power
        self.swr = swr
        self.alc = alc
    }
}
