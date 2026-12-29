import SwiftUI
import Testing
@testable import Cloak

/// The quiet line while there is no connection, on the real screen.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct ConnectingLineTests {
    @Test("spec:messaging/disconnection-shows-quietly")
    func disconnectedFor3Seconds_showsConnecting_andNoError() async throws {
        // Without it no SwiftUI text is among the labels, so the line would never be missed.
        let accessibility = try AccessibilitySwitch(turningOn: .automation)
        defer { accessibility.turnOff() }
        let test = try MessagingScenario([ScriptedTransport(holdsFirst: true)])
        let chat = test.makeChat()
        let window = try TestWindow(ChatThreadView(model: chat))
        defer { window.close() }
        test.messaging.enterForeground()
        await test.clock.sleeps.wait(for: 1)
        _ = try await window.text(showing: "Message")  // drawn
        #expect(!window.accessibilityLabels().contains("Connecting…"))

        test.clock.advance(by: .seconds(3))
        _ = try await window.text(showing: "Connecting")  // Vision reads the ellipsis as three dots.
        #expect(window.accessibilityLabels().contains("Connecting…"))
        #expect(chat.error == nil)

        test.transport(0).release()
        await test.waitUntilOpen()
        try await window.untilDrawn("the chat without the line") {
            !window.accessibilityLabels().contains("Connecting…")
        }
        #expect(chat.error == nil)
    }

    /// VoiceOver says it once, however often the screen around it is drawn again.
    @Test func shownLine_isAnnouncedOnce() async throws {
        let redraws = Redraws()
        var announced: [String] = []
        let window = try TestWindow(RedrawnLine(redraws: redraws) { announced.append($0) })
        defer { window.close() }
        _ = try await window.text(showing: "Connecting")

        redraws.count += 1
        _ = try await window.text(showing: "Drawn 1")

        #expect(announced == ["Connecting…"])
    }
}

@MainActor @Observable private final class Redraws {
    var count = 0
}

private struct RedrawnLine: View {
    let redraws: Redraws
    let announce: @MainActor (String) -> Void

    var body: some View {
        VStack {
            Text(verbatim: "Drawn \(redraws.count)")
            ConnectingLineView(announce: announce)
        }
    }
}
