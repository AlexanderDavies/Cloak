import SwiftUI

/// A quiet line that says the app is trying to reach the server. It mends itself, so it asks nothing of the user.
/// Several screens can show it, and only the one in front has VoiceOver say it, if nobody has yet.
/// Shared UI (Foundation level), so any feature can show it without depending on another.
struct ConnectingLineView: View {
    private static let text: LocalizedStringResource = "Connecting…"

    let isInFront: Bool
    /// Whether it is still to be said. True only once for each time the line begins to show.
    let takeAnnouncement: @MainActor () -> Bool
    let announce: @MainActor (String) -> Void

    static func announce(_ text: String) { AccessibilityNotification.Announcement(text).post() }

    var body: some View {
        NoticeTextView(text: Text(Self.text))
            .padding(.vertical, 4)
            .onChange(of: isInFront, initial: true) {
                if isInFront, takeAnnouncement() { announce(String(localized: Self.text)) }
            }
    }
}

#Preview("Light") {
    ConnectingLineView(isInFront: true, takeAnnouncement: { false }, announce: { _ in })
}

#Preview("Large type, dark") {
    ConnectingLineView(isInFront: true, takeAnnouncement: { false }, announce: { _ in })
        .environment(\.dynamicTypeSize, .accessibility5)
        .preferredColorScheme(.dark)
}
