import SwiftUI
import Testing
@testable import Cloak

/// Small text needs 4.5:1 (WCAG AA), in both appearances.
@Suite @MainActor struct ContrastTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func problemText_canBeRead(scheme: ColorScheme) throws {
        let line = ProblemTextView(text: Text(verbatim: "Something went wrong.")).background(Color(.systemBackground))

        let contrast = try renderedContrast(of: line, in: scheme)

        #expect(contrast >= 4.5, "\(contrast)")
    }

    /// The time or the state alone, so that neither hides the other.
    @Test(arguments: [("10:00", nil), ("", OutgoingState.waiting), ("", .sending)], [ColorScheme.light, .dark])
    func timeAndState_onAnOutgoingBubble_canBeRead(shown: (time: String, state: OutgoingState?), scheme: ColorScheme)
        throws {
        let bubble = ChatBubbleView(
            bubble: ChatBubble(id: "m1", text: "", isMine: true, sentAt: .distantPast, state: shown.state),
            time: shown.time, state: shown.state, tryAgain: {}, end: nil)

        let contrast = try renderedContrast(of: bubble, in: scheme)

        #expect(contrast >= 4.5, "\(contrast)")
    }
}
