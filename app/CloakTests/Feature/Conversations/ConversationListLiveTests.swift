import Foundation
import Testing
@testable import Cloak

/// The open conversation list follows what happens, without a sync or a pull.
@Suite(.timeLimit(.minutes(1))) @MainActor struct ConversationListLiveTests {
    @Test("spec:message-history/list-updates-live")
    func messageArrives_conversationMovesToTheTop() async throws {
        let test = try MessagingScenario()
        try test.save("from bob", at: 10, with: "bob")
        try test.save("from carol", at: 20, with: "carol")
        await test.open()
        let list = test.makeList()
        list.open()
        #expect(list.conversations.map(\.peerSub) == ["carol", "bob"])

        try await test.deliver("news", at: 30, from: "bob")

        #expect(list.conversations.map(\.peerSub) == ["bob", "carol"])
        #expect(list.conversations.first?.lastMessage == "news")
        #expect(list.error == nil)
    }

    @Test func firstMessageOfAContact_startsAConversation() async throws {
        let test = try MessagingScenario()
        await test.open()
        let list = test.makeList()
        list.open()
        #expect(list.conversations.isEmpty)

        try await test.deliver("hello", from: "dave")

        #expect(list.conversations.map(\.peerSub) == ["dave"])
    }

    @Test func ownMessage_isShownWhileItWaits() throws {
        let test = try MessagingScenario()
        try test.save("from carol", at: 20, with: "carol")
        let list = test.makeList()
        list.open()

        try test.add("for bob", to: "bob")

        #expect(list.conversations.map(\.lastMessage) == ["for bob", "from carol"])
    }

    @Test func pulledDown_syncsOverAnOpenConnection() async throws {
        let sync = GatedSync()
        let test = try MessagingScenario(backlog: sync)
        await test.open()
        await sync.started.wait(for: 1)

        await test.makeList().refresh()

        #expect(sync.started.count == 2)
        #expect(test.made.count == 1)
    }

    @Test func pulledDown_whileWaitingToConnect_connectsAtOnce() async throws {
        let test = try MessagingScenario([ScriptedTransport(failures: 1)])
        test.messaging.enterForeground()
        await test.wait { test.connection.nextAttempt != nil }

        await test.makeList().refresh()
        await test.waitUntilOpen()

        #expect(test.made.count == 2)
        #expect(test.clock.now.offset == .zero)
    }

    /// SwiftUI also makes view models that it never shows.
    @Test func neverOpened_followsNothing() async throws {
        let test = try MessagingScenario()
        await test.open()
        let list = test.makeList()

        try await test.deliver("hello")

        #expect(list.conversations.isEmpty)
        #expect(test.repository.listReads.isEmpty)
    }
}
