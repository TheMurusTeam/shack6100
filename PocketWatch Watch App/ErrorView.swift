import SwiftUI

/// The iPhone can't transmit FT8 now: a warning sign, why, and what to do
/// (both from the iPhone, WatchStatus' "err" and "fix"). It goes away by
/// itself when the iPhone can transmit again.
struct ErrorView: View {
    let reason: String
    let fix: String

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.yellow)
                Text(reason.isEmpty ? "Can't transmit" : reason)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if !fix.isEmpty {
                    Text(fix)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)
        }
    }
}

#Preview {
    ErrorView(reason: "Your callsign is not set on the radio", fix: "Set your callsign in the radio's settings.")
}
