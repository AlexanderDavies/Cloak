import SwiftUI

/// A quiet line that says the app is trying to reach the server. It mends itself, so it asks nothing of the user.
/// VoiceOver says it when it appears.
/// Shared UI (Foundation level), so any feature can show it without depending on another.
struct ConnectingLineView: View {
    private static let text: LocalizedStringResource = "Connecting…"

    var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    var body: some View {
        NoticeTextView(text: Text(Self.text))
            .padding(.vertical, 4)
            .onAppear { announce(String(localized: Self.text)) }
    }
}

#Preview("Light") {
    ConnectingLineView()
}

#Preview("Large type, dark") {
    ConnectingLineView()
        .environment(\.dynamicTypeSize, .accessibility5)
        .preferredColorScheme(.dark)
}
