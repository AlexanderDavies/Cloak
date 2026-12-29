import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The real conversation list: what its notices and rows say, and when it is in front.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct ConversationListScreenTests {
    private let test: MessagingScenario

    init() throws { test = try MessagingScenario(backlog: GatedSync([.blocked])) }

    // MARK: - Texts

    @Test func expiryAndSavingFailure_areSaidInFull() async throws {
        try test.expiry.note(OutgoingScenario.start, isBaseline: true)
        try test.save("hello", at: 10)
        let window = try TestWindow(test.makeListView())
        defer { window.close() }

        await test.fetch()

        _ = try await window.text(
            showing: "Some messages sent to you weren't delivered within 30 days and were deleted.", "hello",
            "Couldn't save new messages on this iPhone. Cloak will keep trying.")
    }

    @Test func expiry_showsAboveTheEmptyStateToo() async throws {
        try test.expiry.note(OutgoingScenario.start, isBaseline: true)
        let window = try TestWindow(test.makeListView())
        defer { window.close() }

        _ = try await window.text(showing: "weren't delivered within 30 days", "No conversations yet")
    }

    /// The asterisks are the user's, not formatting.
    @Test func unsentLatestMessage_saysNotSent_withTheMessage() async throws {
        let accessibility = try AccessibilitySwitch(turningOn: .automation)
        defer { accessibility.turnOff() }
        try test.save("a **lost** one", at: 10, with: "bob", isMine: true, status: .failed)
        try test.save("arrived", at: 20, with: "carol", isMine: true)
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        _ = try await window.text(showing: "arrived", "Not sent: a")

        let labels = window.accessibilityLabels()

        #expect(labels.contains { $0.contains("bob") && $0.contains("Not sent: a **lost** one") }, "\(labels)")
        #expect(labels.contains { $0.contains("carol") && $0.contains("arrived") }, "\(labels)")
        #expect(!labels.contains { $0.contains("carol") && $0.contains("Not sent") })
    }

    /// "Not sent" alone fills a line there.
    @Test func unsentLatestMessage_atTheLargestTextSize_stillShowsTheMessage() async throws {
        try test.save("tickets", at: 10, isMine: true, status: .failed)
        let window = try TestWindow(test.makeListView(), textSize: .accessibilityExtraExtraExtraLarge)
        defer { window.close() }

        _ = try await window.text(showing: "Not sent", "tickets")
    }

    // MARK: - In front

    /// A chat with somebody else says nothing of it, so nobody was told before the user is back on the list.
    @Test func chatOnTop_theListTellsOnlyAfterGoingBack() async throws {
        try test.save("hello", at: 10, with: "bob")
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        try await window.openFirstConversation()
        await test.repository.waitUntilAChatReads("hello")
        try await window.untilTransitionEnds(screens: 2)

        try test.receiveUnopenable("c1", from: "carol")
        try await window.untilTransitionEnds(screens: 2)
        #expect(try test.untoldIds() == ["c1"])

        try test.receiveUnopenable("b1", from: "bob")
        _ = try await window.text(showing: "A message couldn't be opened")
        #expect(try test.untoldIds() == ["c1"])

        try await window.goBack()
        _ = try await window.text(showing: "1 message couldn't be opened")
        #expect(try test.untoldIds().isEmpty)
    }

    /// The chat still moves off the screen, but whatever comes now is the list's to tell.
    @Test func chatBeingLeft_tellsNothingMore() async throws {
        try test.save("hello", at: 10, with: "bob")
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        try await window.openFirstConversation()
        await test.repository.waitUntilAChatReads("hello")
        try await window.untilTransitionEnds(screens: 2)

        try await window.goBack()
        try await window.untilDrawn("the chat on its way out") { window.isInTransition }
        try test.receiveUnopenable("b1", from: "bob")
        #expect(window.isInTransition)

        _ = try await window.text(showing: "1 message couldn't be opened")
    }

    /// The app is covered, and uncovered again, without any other change of the screen.
    @Test func coveredApp_tellsOnceUncovered() async throws {
        let app = Covering()
        test.isAppInFront = { !app.isCovered }
        try test.save("hello", at: 10)
        app.isCovered = true
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        _ = try await window.text(showing: "hello")
        try test.receiveUnopenable("b1")
        try await window.untilTransitionEnds(screens: 1)
        #expect(try test.untoldIds() == ["b1"])

        app.isCovered = false

        _ = try await window.text(showing: "1 message couldn't be opened")
        #expect(try test.untoldIds().isEmpty)
    }
}

@MainActor @Observable private final class Covering {
    var isCovered = false
}
