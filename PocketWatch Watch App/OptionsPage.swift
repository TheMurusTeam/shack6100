import SwiftUI

/// The options (ContentView's left page): FT8 / FT4 / FT2, the band and
/// the RF power, as on the iPhone (the lists come from it). A mode or band
/// is sent at once, and the iPhone stops transmitting first, as with its
/// own menus; the power with − and + (0.5 W a step, 0.5…10 W), sent a
/// moment after the last tap.
struct OptionsPage: View {
    @ObservedObject var model: WatchModel

    /// RF power shown; the iPhone's value wins again a moment after the
    /// last local change.
    @State private var power = 50
    @State private var localPowerUntil = Date.distantPast
    @State private var powerSend: Task<Void, Never>?

    /// RF power per tap (percent: 0.5 W).
    private static let powerStep = 5

    var body: some View {
        let s = model.state
        List {
            Section("RF power") {
                HStack(spacing: 6) {
                    stepButton("minus") { setPower(power - Self.powerStep) }
                    Text(s.power == nil ? "—" : String(format: "%.1f W", Double(power) / 10))
                        .font(.system(size: 18, weight: .semibold, design: .monospaced))
                        .frame(maxWidth: .infinity)
                    stepButton("plus") { setPower(power + Self.powerStep) }
                }
                .disabled(s.power == nil || !model.isReachable)
            }
            if !s.modes.isEmpty {
                Section("Mode") {
                    ForEach(s.modes, id: \.self) { name in
                        choice(name, ticked: name == s.mode) { model.chooseMode(name) }
                    }
                }
            }
            if !s.bands.isEmpty {
                Section("Band") {
                    ForEach(s.bands, id: \.self) { name in
                        choice(name, ticked: name == s.band) { model.chooseBand(name) }
                    }
                }
            }
        }
        .onAppear { if let p = s.power { power = p } }
        .onChange(of: model.state.power) { _, p in
            if let p, Date() > localPowerUntil { power = p }
        }
    }

    private func stepButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .bold))
                .frame(width: 40, height: 36)
                .background(Circle().fill(Color.orange.opacity(0.8)))
        }
        .buttonStyle(.plain)
    }

    private func choice(_ name: String, ticked: Bool, action: @escaping () -> Void) -> some View {
        Button {
            if !ticked { action() }
        } label: {
            HStack {
                Text(name)
                Spacer()
                if ticked { Image(systemName: "checkmark").foregroundStyle(.green) }
            }
        }
        .disabled(!model.isReachable)
    }

    private func setPower(_ p: Int) {
        let p = min(max(p, Self.powerStep), 100)
        guard p != power else { return }
        power = p
        localPowerUntil = Date().addingTimeInterval(2)
        powerSend?.cancel()
        powerSend = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            model.setPower(p)
        }
    }
}
