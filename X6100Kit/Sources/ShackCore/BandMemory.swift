import Foundation
import X6100Kit

/// The last frequency and mode of each band of the BAND menu, kept in the
/// preferences: choosing a band from the menu keeps where the radio is
/// (in the band it is in) and goes back to where it was in the new one.
public enum BandMemory {
    public struct Entry: Codable, Equatable, Sendable {
        public var hz: Int
        public var mode: OperatingMode
    }

    private static let key = "BandMemory"

    private static var entries: [String: Entry] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let e = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
            return e
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: key) }
        }
    }

    /// The band of the menu a frequency is in (the first, if two overlap).
    public static func band(at hz: Int) -> QuickBand? {
        QuickBand.all.first { $0.contains(hz) }
    }

    /// Keeps `hz` and `mode` for the band they are in (nothing outside the
    /// menu's bands).
    public static func remember(hz: Int, mode: OperatingMode) {
        guard let b = band(at: hz) else { return }
        entries[b.name] = Entry(hz: hz, mode: mode)
    }

    /// Where to go in a band: where the radio last was in it, else its start
    /// (mode nil: the radio's own for the band).
    public static func destination(in band: QuickBand) -> (hz: Int, mode: OperatingMode?) {
        if let e = entries[band.name], band.contains(e.hz) { return (e.hz, e.mode) }
        return (band.lower, nil)
    }

    /// Choosing `band` from the menu: the current frequency and mode are
    /// kept for their band, the radio goes to where it was in `band`, in
    /// its mode (set again once the radio has moved: on a band change it
    /// takes the band's own mode). The first time in a band, in PHONE: the
    /// sideband on an amateur or CB band, else AM, and PHONE's filter
    /// (RadioSettingsSession.enterPhoneBand), once the radio is there.
    @MainActor
    public static func go(to band: QuickBand, radio: Radio) {
        if let f = radio.frequency, let m = radio.mode { remember(hz: f, mode: m) }
        let d = destination(in: band)
        radio.setFrequency(d.hz)
        guard let mode = d.mode else {
            guard AppModel.shared.app == .voice else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated {
                    guard AppModel.shared.app == .voice, radio.frequency == d.hz else { return }
                    AppModel.shared.session.enterPhoneBand()
                }
            }
            return
        }
        if radio.mode != mode { radio.setMode(mode) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            MainActor.assumeIsolated {
                guard radio.frequency == d.hz, radio.mode != mode else { return }
                radio.setMode(mode)
            }
        }
    }
}
