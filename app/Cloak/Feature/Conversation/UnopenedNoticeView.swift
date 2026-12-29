import SwiftUI

/// The count of messages that couldn't be opened, the first line under a screen's list. VoiceOver says it when it
/// appears and when it rises on the screen in front.
struct UnopenedNoticeView: View {
    private struct Said: Equatable {
        let isInFront: Bool
        let text: String
    }

    let text: String
    let isInFront: Bool
    /// What is still to be said. It can be more than `text`, which is as of the frame before.
    let takeAnnouncement: @MainActor () -> String?
    let announce: @MainActor (String) -> Void
    /// Whether the user can see its end, without which it does not count as told.
    let visibilityChanged: @MainActor (Bool) -> Void

    var body: some View {
        ProblemTextView(text: Text(text))
            .onEndVisibilityChange(perform: visibilityChanged)
            .onChange(of: Said(isInFront: isInFront, text: text), initial: true) {
                if isInFront, let text = takeAnnouncement() { announce(text) }
            }
    }
}
