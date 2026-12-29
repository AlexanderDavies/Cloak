import Foundation
import Testing
@testable import Cloak

/// The conversation list and an open chat stay in place under the sign-in screen, so signing in again has to bring
/// them up to date. The real screens doing so are in `SignedInAgainScreenTests.swift`.
@Suite(.timeLimit(.minutes(1))) @MainActor struct SignedInAgainTests {
    @Test("spec:sign-in-session/signing-in-again-catches-up")
    func connected_fetchesAgain_andClearsTheOldErrorOfTheList() async throws {
        let sync = GatedSync([.blocked])
        let test = try MessagingScenario(backlog: sync)
        let list = test.makeList()
        list.open()
        await test.fetch()
        #expect(list.error != nil)

        test.messaging.signedInAgain()
        await sync.started.wait(for: 2)
        await test.wait { list.error == nil }

        #expect(sync.started.count == 2)
        #expect(test.made.count == 1)
    }

    /// The server refuses the ended sign-in's token, so there was no connection.
    @Test("spec:sign-in-session/signing-in-again-catches-up")
    func disconnected_connectsAtOnce_andTheOpenChatGetsWhatItMissed() async throws {
        let tokens = EndingSignIn()
        let backlog = ServedBacklog()
        let database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
        let receiver = FakeMessageReceiver(try GRDBMessageRepository(database: database))
        backlog.messages = [try .readable("missed", id: "missed")]
        let test = try MessagingScenario(
            then: { ScriptedTransport(refusing: ["first"]) }, database: database, receiver: receiver,
            backlog: backlog.sync(to: receiver, in: database, tokens: tokens), tokens: tokens)
        test.messaging.enterForeground()
        let chat = test.openChat()
        chat.send("written meanwhile")
        await test.wait { test.connection.nextAttempt != nil }
        #expect(chat.bubbles.map(\.status) == [.sending])

        tokens.signInAgain()
        test.messaging.signedInAgain()
        await test.waitUntilOpen()
        await test.wait { chat.bubbles.count == 2 && chat.bubbles.allSatisfy { $0.status == .sent } }

        #expect(chat.bubbles.map(\.text) == ["missed", "written meanwhile"])
        #expect(chat.error == nil)
        #expect(test.clock.now.offset == .zero)
        #expect(test.transports.last?.acceptedTokens == ["again"])
    }

    // MARK: - Looking someone up

    @Test func lookup_clearsTheOldError_andKeepsWhatWasTyped() async {
        let lookup = StartConversationViewModel(
            lookup: FixedLookup(result: .failure(.unauthorized)), tokens: FakeAccessTokens(failure: .rejected))
        lookup.handle = "bob"
        await lookup.resolve()
        #expect(lookup.state == .failed("Couldn't look up that person. Try again."))

        lookup.signedInAgain()

        #expect(lookup.state == .idle)
        #expect(lookup.handle == "bob")
    }

    @Test func lookupsAnswer_isKept() async {
        let lookup = StartConversationViewModel(
            lookup: FixedLookup(result: .failure(.notFound)), tokens: FakeAccessTokens())
        await lookup.resolve()

        lookup.signedInAgain()

        #expect(lookup.state == .notFound)
    }
}
