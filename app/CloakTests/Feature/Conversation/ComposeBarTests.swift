import SwiftUI
import Testing
@testable import Cloak

/// The compose bar on the real screen. What it lets the user send is in `ComposerTests`.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct ComposeBarTests {
    private static let line = "This message is too long. Shorten it to send."

    private let test: MessagingScenario
    private let tooLong = String(repeating: "a", count: MessageContent.maximumSize)

    init() throws { test = try MessagingScenario() }

    @Test func tooLongDraft_showsWhyItCannotBeSent() async throws {
        let composer = Composer()
        composer.draft = tooLong
        let window = try TestWindow(ChatThreadView(model: test.makeChat(), composer: composer))
        defer { window.close() }

        _ = try await window.text(showing: Self.line)
    }

    @Test func send_isALabelledButtonOf44Points() async throws {
        let accessibility = try AccessibilitySwitch(turningOn: .automation)
        defer { accessibility.turnOff() }
        let chat = test.makeChat()
        let composer = Composer()
        let window = try TestWindow(ChatThreadView(model: chat, composer: composer))
        defer { window.close() }
        try await window.untilDrawn("the button") { window.accessibilityElement(labelled: "Send") != nil }
        let disabled = try #require(window.accessibilityElement(labelled: "Send"))
        #expect(disabled.accessibilityTraits.contains([.button, .notEnabled]))
        #expect(disabled.accessibilityFrame.height >= 44)
        #expect(disabled.accessibilityFrame.width >= 44)

        composer.draft = "hello"
        try await window.untilDrawn("the enabled button") {
            window.accessibilityElement(labelled: "Send")?.accessibilityTraits.contains(.notEnabled) == false
        }

        #expect(window.accessibilityElement(labelled: "Send")?.accessibilityActivate() == true)
        #expect(chat.bubbles.map(\.text) == ["hello"])
    }

    /// Without it, VoiceOver finds Send disabled for no reason.
    @Test func tooLongDraft_isAnnouncedOnceEachTimeTheLineAppears() async throws {
        var announced: [String] = []
        let composer = Composer()
        let window = try TestWindow(
            ChatThreadView(model: test.makeChat(), composer: composer) { announced.append($0) })
        defer { window.close() }
        _ = try await window.text(showing: "Message")
        #expect(announced.isEmpty)

        composer.draft = tooLong
        try await window.untilDrawn("the line") { !announced.isEmpty }
        composer.draft += "a"
        try await window.untilDrawn("a frame") { true }
        #expect(announced == [Self.line])

        composer.draft = "short"
        try await window.untilDrawn("a frame") { true }
        composer.draft = tooLong
        try await window.untilDrawn("the line again") { announced.count > 1 }
        #expect(announced == [Self.line, Self.line])
    }

    /// Nobody hears it behind the lock, so it is still to be said afterwards.
    @Test func tooLongDraftBehindTheLock_isAnnouncedOnceUncovered() async throws {
        let cover = Cover()
        test.isAppInFront = { !cover.isOn }
        var announced: [String] = []
        let composer = Composer()
        composer.draft = tooLong
        let window = try TestWindow(
            ChatThreadView(model: test.makeChat(), composer: composer) { announced.append($0) })
        defer { window.close() }
        _ = try await window.text(showing: Self.line)
        #expect(announced.isEmpty)

        for isOn in [false, true, false] {
            cover.isOn = isOn
            try await window.untilDrawn("a frame") { true }
        }

        #expect(announced == [Self.line])
    }
}

/// Lies over the app while it is on.
@MainActor @Observable private final class Cover {
    var isOn = true
}
