import SwiftUI

/// FT8 from the iPhone, three pages side by side (swipe left / right),
/// the middle one first:
///   - left, OptionsPage: mode, band, RF power;
///   - middle: under the clock's row the transmitter's state (Ready, CQ,
///     calling a station, on the air, an error) and the latest event for a
///     few seconds; the newest messages first, coloured as on the radio
///     (CQ green, to you red, yours blue, the DX station amber), with
///     nothing on the air tapping a green or red one answers it; in the
///     bottom bar one button, CQ when idle, HALT otherwise;
///   - right, WaterfallPage, streamed from the iPhone only while it shows
///     and the app is active.
/// iPhone unreachable: no button, no taps, the state says so. The iPhone
/// can't transmit: ErrorView in place of the middle page.
struct ContentView: View {
    @ObservedObject var model: WatchModel
    @Environment(\.scenePhase) private var scenePhase

    private enum Page { case options, messages, waterfall }
    @State private var page = Page.messages

    var body: some View {
        let s = model.state
        if s.app.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "iphone")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("Open FT8 on the iPhone")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .padding()
        } else {
            TabView(selection: $page) {
                OptionsPage(model: model)
                    .tag(Page.options)
                NavigationStack {
                    if !model.iPhoneAway, s.tx == .error {
                        ErrorView(reason: s.error, fix: s.fix)
                    } else {
                        VStack(spacing: 2) {
                            StatusLine(model: model)
                            messages(s)
                        }
                        .toolbar {
                            ToolbarItemGroup(placement: .bottomBar) {
                                // Dimmed, the button stays as it was (WatchConnectivity
                                // calls the iPhone unreachable then).
                                if model.isReachable || !model.isActive { MainButton(model: model) }
                            }
                        }
                    }
                }
                .tag(Page.messages)
                WaterfallPage(model: model)
                    .tag(Page.waterfall)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .onChange(of: page) { _, _ in streamWaterfall() }
            .onChange(of: scenePhase) { _, phase in
                model.setActive(phase == .active)
                streamWaterfall()
            }
            .onChange(of: model.isReachable) { _, _ in streamWaterfall() }
            .onAppear {
                model.setActive(scenePhase == .active)
                streamWaterfall()
            }
            .onDisappear { model.setWaterfall(false) }
        }
    }

    /// The iPhone sends the waterfall only while its page shows.
    private func streamWaterfall() {
        model.setWaterfall(page == .waterfall && scenePhase == .active)
    }

    /// Rows can be answered: the iPhone there, nothing on the air.
    private var canTap: Bool { model.isReachable && model.state.tx == .idle }

    private func messages(_ s: WatchModel.State) -> some View {
        List {
            Section {
                if s.rows.isEmpty {
                    Text("No messages yet")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(s.rows) { row in
                    if row.kind == "sep" {
                        // A slot: its time only, small, no frame.
                        Text(row.time)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                            .frame(minHeight: 14)
                    } else {
                        MessageRow(row: row)
                            .listRowBackground(Self.fill(row.kind).clipShape(RoundedRectangle(cornerRadius: 8)))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard canTap, row.canAnswer else { return }
                                model.answer(row)
                            }
                    }
                }
            }
        }
        // Low rows allowed: the slots' separators are a small line.
        .environment(\.defaultMinListRowHeight, 14)
    }

    /// The radio's colours (as the iPhone's list).
    static func fill(_ kind: String) -> Color {
        switch kind {
        case "cq": return Color(red: 0, green: 0.43, blue: 0)
        case "me": return Color(red: 0.5, green: 0, blue: 0)
        case "tx": return Color(red: 0, green: 0, blue: 0.5)
        case "dx": return Color(red: 0.55, green: 0.36, blue: 0)
        default: return Color(white: 0.12)
        }
    }
}

/// The transmitter's state in one line, coloured: CQ blue, a call yellow,
/// "TX" in red in front while on the air; under it the latest event for a
/// few seconds.
struct StatusLine: View {
    @ObservedObject var model: WatchModel

    var body: some View {
        VStack(spacing: 1) {
            (onAir ? Text("TX ").foregroundStyle(.red) + Text(text).foregroundStyle(color)
                   : Text(text).foregroundStyle(color))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .font(.system(size: 15, weight: .semibold))
            if let line = model.eventLine {
                Text(line)
                    .font(.caption2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var s: WatchModel.State { model.state }
    private var onAir: Bool { !model.iPhoneAway && (s.tx == .txCQ || s.tx == .txCall) }

    /// The try going out now or next, of the most (8).
    private var tries: String { s.maxTries > 0 ? "  \(min(s.tries + 1, s.maxTries))/\(s.maxTries)" : "" }

    /// Without "TX" (added in red when on the air).
    private var text: String {
        guard !model.iPhoneAway else { return "iPhone unreachable" }
        switch s.tx {
        case .idle: return "Ready"
        case .cqArmed, .txCQ: return "CQ" + tries
        case .callArmed: return "Call \(s.dx)" + tries
        case .txCall: return s.dx + tries
        case .error: return s.error
        }
    }

    private var color: Color {
        guard !model.iPhoneAway else { return .secondary }
        switch s.tx {
        case .idle: return .secondary
        case .cqArmed, .txCQ: return .blue
        case .callArmed, .txCall: return .yellow
        case .error: return .yellow
        }
    }
}

/// The one button, in the bottom bar: CQ (blue) when idle, HALT (red)
/// otherwise.
struct MainButton: View {
    @ObservedObject var model: WatchModel

    var body: some View {
        let idle = model.state.tx == .idle
        Button(idle ? "CQ" : "HALT") {
            if idle { model.callCQ() } else { model.halt() }
        }
        .font(.system(size: 17, weight: .bold))
        .tint(idle ? .blue : .red)
    }
}

/// One message: the text, then the sender's flag and country and the
/// signal (dB, the number only).
struct MessageRow: View {
    let row: WatchModel.Row

    /// The text 2 points under watchOS's body size (16 here): lower rows.
    static let textSize: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(row.text)
                .font(.system(size: Self.textSize, design: .monospaced))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            HStack(spacing: 6) {
                Text(row.country)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(row.snr)
                    .font(.system(.caption2, design: .monospaced))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

#Preview {
    ContentView(model: WatchModel())
}
