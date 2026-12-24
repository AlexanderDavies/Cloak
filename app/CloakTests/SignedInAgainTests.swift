import Foundation
import Testing
@testable import Cloak

/// The conversation list and an open chat stay in place under the sign-in screen, so signing in again has to tell
/// them to catch up. The real screens doing so are in `SignedInAgainScreenTests.swift`.
@Suite(.timeLimit(.minutes(1))) @MainActor struct SignedInAgainTests {
    private static let connectError = "Couldn't connect for new messages. Reopen the conversation to retry."
    private static let sendError = "Your message couldn't be sent."

    // MARK: - Conversation list

    @Test("spec:sign-in-session/signing-in-again-catches-up")
    func list_syncsAgain_andClearsTheOldError() async throws {
        let sync = GatedSync([.unreachable])
        let list = ConversationListViewModel(repository: try WatchedRepository(), backlogSync: sync, settleDelay: .zero)
        await list.refresh()
        #expect(list.error != nil)

        await list.signedInAgain()

        // Twice, as when the list appears: the second collects what the server was still holding back.
        #expect(sync.started.count == 3)
        #expect(list.error == nil)
    }

    /// The running sync can be the ended sign-in's, about to fail, so it does not count.
    @Test func signedInAgainDuringASync_syncsOnceMoreAfterIt() async throws {
        let sync = GatedSync([.unreachable], gated: true)
        let list = ConversationListViewModel(repository: try WatchedRepository(), backlogSync: sync, settleDelay: .zero)
        let old = Task { await list.refresh() }
        await sync.started.wait(for: 1)

        let again = Task { await list.signedInAgain() }
        let pull = Task { await list.refresh() }
        // Queued behind both, so both are waiting for the old sync once this returns.
        await Task {}.value
        #expect(sync.started.count == 1)
        for number in 2...3 {
            sync.release()
            await sync.started.wait(for: number)
        }
        sync.release()
        for task in [old, again, pull] { await task.value }

        #expect(sync.started.count == 3)
        #expect(sync.mostAtOnce == 1)
        #expect(list.error == nil)
    }

    @Test func pulledDownDuringASync_joinsIt() async throws {
        let sync = GatedSync(gated: true)
        let list = ConversationListViewModel(repository: try WatchedRepository(), backlogSync: sync)
        let first = Task { await list.refresh() }
        await sync.started.wait(for: 1)

        // The second task queues behind the pull, so the pull has asked for its sync once this returns.
        let pull = Task { await list.refresh() }
        await Task {}.value
        sync.release()
        await first.value
        await pull.value

        #expect(sync.started.count == 1)
        #expect(list.syncCount == 1)
    }

    // MARK: - Open chat

    @Test("spec:sign-in-session/signing-in-again-catches-up")
    func disconnectedChat_connectsAgain_andClearsTheOldErrors() async throws {
        let transport = ScriptedTransport(failures: 1)
        let repository = try WatchedRepository()
        let chat = makeChat(transport, repository)
        await chat.start()
        #expect(chat.error == Self.connectError)
        await chat.send("before")
        #expect(chat.error == Self.sendError)

        chat.signedInAgain()

        #expect(chat.error == nil)
        #expect(chat.restartCount == 1)
        let connection = Task { await chat.start() }
        await transport.opened.wait(for: 1)
        #expect(chat.error == nil)
        // The failed message stays failed: only the user sends it again.
        #expect(chat.bubbles.map(\.status) == [.failed])
        #expect(transport.sent.isEmpty)
        await chat.send("after")
        #expect(transport.sent.count == 1)
        #expect(chat.bubbles.map(\.status) == [.failed, .sent])
        connection.cancel()
        await connection.value
    }

    @Test func connectedChat_doesNotConnectTwice() async throws {
        let transport = ScriptedTransport()
        let chat = makeChat(transport, try WatchedRepository())
        let connection = Task { await chat.start() }
        await transport.opened.wait(for: 1)

        chat.signedInAgain()

        #expect(chat.restartCount == 0)
        // And it is not remembered: a later drop is reported, as ever.
        transport.drop()
        await connection.value
        #expect(transport.attempts.count == 1)
        #expect(chat.error == Self.connectError)
    }

    /// The attempt can be the ended sign-in's, about to fail. A message sent meanwhile waits for the next one.
    @Test func connectingChat_whoseAttemptFails_triesOnceMore() async throws {
        let transport = ScriptedTransport(failures: 1, holdsFirst: true)
        let chat = makeChat(transport, try WatchedRepository())
        let connection = Task { await chat.start() }
        await transport.attempts.wait(for: 1)

        chat.signedInAgain()
        let send = Task { await chat.send("draft") }
        await waitUntil { !chat.bubbles.isEmpty }
        transport.release()
        await send.value

        #expect(chat.restartCount == 0)
        #expect(transport.attempts.count == 2)
        #expect(transport.sent.count == 1)
        #expect(chat.bubbles.map(\.status) == [.sent])
        #expect(chat.error == nil)
        connection.cancel()
        await connection.value
    }

    @Test func connectingChat_whoseAttemptSucceeds_keepsThatConnection() async throws {
        let transport = ScriptedTransport(holdsFirst: true)
        let chat = makeChat(transport, try WatchedRepository())
        let connection = Task { await chat.start() }
        await transport.attempts.wait(for: 1)

        chat.signedInAgain()
        transport.release()
        await transport.opened.wait(for: 1)
        transport.drop()
        await connection.value

        #expect(chat.restartCount == 0)
        #expect(transport.attempts.count == 1)
        #expect(chat.error == Self.connectError)
    }

    @Test func closedChat_isNotConnectedAgain() async throws {
        let transport = ScriptedTransport(holdsFirst: true)
        let chat = makeChat(transport, try WatchedRepository())
        let connection = Task { await chat.start() }
        await transport.attempts.wait(for: 1)

        chat.signedInAgain()
        connection.cancel()
        transport.release()
        await connection.value

        #expect(transport.attempts.count == 1)
        #expect(chat.error == nil)
    }

    /// Reading the history again adds the missed messages in their place and keeps what is only on screen.
    @Test func historyReadAgain_addsMissedMessages_andKeepsUnsavedOnes() async throws {
        let repository = try WatchedRepository()
        try repository.save(message("old", at: 10))
        let chat = makeChat(ScriptedTransport(), FlakySaveRepository(wrapping: repository, failures: 100))
        chat.loadHistory()
        let unsaved = try MessageContent(sentAt: Date(timeIntervalSince1970: 30), text: "unsaved").serialized()
        await chat.receive(MessageEnvelope(
            messageId: "unsaved", toSub: "alice", toDeviceId: 1, fromDeviceId: 1, messageType: .normal,
            conversationId: "c", ciphertext: unsaved.base64EncodedString(), fromSub: "bob"))
        try repository.save(message("missed", at: 20))

        chat.loadHistory()

        #expect(chat.bubbles.map(\.id) == ["old", "missed", "unsaved"])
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

    // MARK: - Helpers

    private func makeChat(_ transport: ScriptedTransport, _ repository: any MessageRepository) -> ChatThreadViewModel {
        ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), myDeviceId: 1, repository: repository,
            mySub: "alice", bundleClient: UnreachableBundleClient(), establisher: FixedSessions(exists: true),
            crypto: ReadableCrypto(), transport: transport, tokens: FakeAccessTokens())
    }

    private func message(_ id: String, at seconds: TimeInterval) -> StoredMessage {
        StoredMessage(
            messageId: id, conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob", isMine: false,
            sentAt: Date(timeIntervalSince1970: seconds), body: id, status: .sent)
    }
}
