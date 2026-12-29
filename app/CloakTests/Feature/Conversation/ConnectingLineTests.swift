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

    /// VoiceOver says it once for each time the connection is away, whichever screens the user goes to meanwhile.
    @Test func eachOutage_isAnnouncedOnce_acrossScreens() async throws {
        var announced: [String] = []
        let test = try MessagingScenario([ScriptedTransport(holdsFirst: true), ScriptedTransport(holdsFirst: true)])
        try test.save("hello", at: 10)
        let window = try TestWindow(test.makeListView { announced.append($0) })
        defer { window.close() }
        test.messaging.enterForeground()
        await test.clock.sleeps.wait(for: 1)
        _ = try await window.text(showing: "hello")
        #expect(announced.isEmpty)

        test.clock.advance(by: .seconds(3))
        _ = try await window.text(showing: "hello", "Connecting")
        #expect(announced == ["Connecting…"])

        try await window.openFirstConversation()
        try await window.untilTransitionEnds(screens: 2)
        _ = try await window.text(showing: "Message", "Connecting")
        try await window.goBack()
        try await window.untilTransitionEnds(screens: 1)
        _ = try await window.text(showing: "Chats", "Connecting")
        #expect(announced == ["Connecting…"])

        test.transport(0).release()
        await test.waitUntilOpen()
        try await window.openFirstConversation()
        try await window.untilTransitionEnds(screens: 2)
        test.transport(0).drop()
        await test.pass { test.messaging.showsConnecting }
        _ = try await window.text(showing: "Message", "Connecting")
        #expect(announced == ["Connecting…", "Connecting…"])
    }

    /// Nobody hears it behind the lock, so it is still to be said afterwards.
    @Test func outageBeginsWhileTheAppIsCovered_isAnnouncedOnceUncovered() async throws {
        let line = Line()
        var announced: [String] = []
        let test = try MessagingScenario([ScriptedTransport(holdsFirst: true)])
        test.messaging.enterForeground()
        await test.clock.sleeps.wait(for: 1)
        test.clock.advance(by: .seconds(3))
        await test.wait { test.messaging.showsConnecting }
        let window = try TestWindow(CoveredLine(line: line, messaging: test.messaging) { announced.append($0) })
        defer { window.close() }
        _ = try await window.text(showing: "Connecting")
        #expect(announced.isEmpty)

        for isInFront in [true, false, true] {
            line.isInFront = isInFront
            _ = try await window.text(showing: isInFront ? "uncovered" : "behind")
        }

        #expect(announced == ["Connecting…"])
    }
}

@MainActor @Observable private final class Line {
    var isInFront = false
}

private struct CoveredLine: View {
    let line: Line
    let messaging: Messaging
    let announce: @MainActor (String) -> Void

    var body: some View {
        VStack {
            Text(verbatim: line.isInFront ? "uncovered" : "behind")
            ConnectingLineView(
                isInFront: line.isInFront, takeAnnouncement: messaging.takeConnectingAnnouncement, announce: announce)
        }
    }
}
