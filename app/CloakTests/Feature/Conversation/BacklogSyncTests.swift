import Foundation
import GRDB
import Testing
@testable import Cloak

@Suite struct BacklogSyncTests {
    private static let mySub = "alice"

    private func makeHarness() throws -> (repository: GRDBMessageRepository, cursor: GRDBBacklogCursor) {
        let path = NSTemporaryDirectory() + UUID().uuidString + ".sqlite"
        let database = try EncryptedDatabase.open(path: path, passphrase: "test-pass")
        return (try GRDBMessageRepository(database: database), try GRDBBacklogCursor(database: database))
    }

    private func makeSync(
        client: MessageHistoryClient,
        crypto: MessageCrypting,
        repository: MessageRepository,
        cursor: BacklogCursorStore
    ) -> BacklogSync {
        BacklogSync(client: client, crypto: crypto, repository: repository, cursor: cursor,
                    mySub: Self.mySub, tokens: FakeAccessTokens())
    }

    /// The locally-derived key every message from `bob` must land under, regardless of what
    /// `conversationId` the server sent.
    private static let bobConversation = ConversationKey.of([mySub, "bob"])

    private func backlogMessage(id: String, ciphertext: String, cursor: String) -> BacklogMessage {
        BacklogMessage(
            messageId: id, fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: .normal,
            conversationId: Self.bobConversation, ciphertext: ciphertext, cursor: cursor)
    }

    @Test("spec:message-history/backlog-is-decrypted-persisted-and-the-cursor-advanced")
    func decryptsPersistsAndAdvancesCursor() async throws {
        let harness = try makeHarness()
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 5), text: "hello").serialized()
        let backlogMessage = BacklogMessage(
            messageId: "m1", fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: .normal,
            conversationId: Self.bobConversation, ciphertext: Data("ct".utf8).base64EncodedString(), cursor: "cur-1")
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [backlogMessage], hasMore: false)]),
            crypto: FakeMessageCrypto(decryptResult: content),
            repository: harness.repository, cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(outcome == .completed)
        #expect(try harness.repository.loadThread(conversationId: Self.bobConversation).first?.body == "hello")
        #expect(harness.cursor.highWaterMark() == "cur-1")
    }

    /// The regression guard for the branch's worst failure mode. Live `/ws` delivery persists a
    /// message without touching the cursor, so the server re-serves it on the next launch. Its
    /// message key is already consumed, so decrypting again always throws (`duplicatedMessage`) —
    /// which, before the pre-decrypt dedupe, stopped `consume` and left the cursor pinned forever,
    /// killing the backlog from the very first live-delivered message onward.
    @Test("spec:message-history/stored-message-is-not-decrypted-again")
    func skipsAlreadyStoredMessageWithoutDecryptingAndStillAdvances() async throws {
        let harness = try makeHarness()
        try harness.repository.save(StoredMessage(
            messageId: "live-1", conversationId: Self.bobConversation, peerSub: "bob",
            isMine: false, sentAt: Date(timeIntervalSince1970: 5), body: "arrived live", status: .sent))
        let alreadyDelivered = BacklogMessage(
            messageId: "live-1", fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: .normal,
            conversationId: Self.bobConversation, ciphertext: Data("ct".utf8).base64EncodedString(), cursor: "cur-1")
        // Fails every decrypt, exactly like a ratchet that has already consumed the message key.
        let crypto = FakeMessageCrypto(decryptResult: Data(), failsEveryDecrypt: true)
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [alreadyDelivered], hasMore: false)]),
            crypto: crypto, repository: harness.repository, cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(crypto.decryptCallCount == 0)
        #expect(harness.cursor.highWaterMark() == "cur-1")
        #expect(outcome == .completed)
        #expect(try harness.repository.loadThread(conversationId: Self.bobConversation).count == 1)
    }

    /// A failed dedupe check must stop, not skip: skipping would risk a destructive re-decrypt of a
    /// message this device may already hold, while stopping only defers it to the next sync.
    @Test func stopsWhenTheDedupeCheckItselfFails() async throws {
        let harness = try makeHarness()
        let message = BacklogMessage(
            messageId: "m1", fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: .normal,
            conversationId: Self.bobConversation, ciphertext: Data("ct".utf8).base64EncodedString(), cursor: "cur-1")
        let crypto = FakeMessageCrypto(decryptResult: Data())
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [message], hasMore: false)]),
            crypto: crypto, repository: ContainsThrowingRepository(), cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(crypto.decryptCallCount == 0)
        #expect(harness.cursor.highWaterMark() == nil)
        #expect(outcome == .blocked)
    }

    /// The server's `conversationId` is not trusted as the local history key: a wrong value would
    /// file decrypt-once plaintext under a conversation no screen can ever query. Mirrors the same
    /// guard in `ChatThreadViewModel.receive`.
    @Test func filesMessagesUnderTheLocallyDerivedConversationKey() async throws {
        let harness = try makeHarness()
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 5), text: "hello").serialized()
        let mismatched = BacklogMessage(
            messageId: "m1", fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: .normal,
            conversationId: "not-the-real-conversation-id",
            ciphertext: Data("ct".utf8).base64EncodedString(), cursor: "cur-1")
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [mismatched], hasMore: false)]),
            crypto: FakeMessageCrypto(decryptResult: content),
            repository: harness.repository, cursor: harness.cursor)

        await sync.sync()

        #expect(try harness.repository.loadThread(conversationId: Self.bobConversation).first?.body == "hello")
        #expect(try harness.repository.loadThread(conversationId: "not-the-real-conversation-id").isEmpty)
    }

    /// A message that cannot be decrypted never will be — the ratchet consumes a message key on the
    /// first attempt, and a message encrypted to a since-replaced identity has no key at all. Holding
    /// the cursor on it would wedge every later message behind it forever, so it is skipped and
    /// counted. The `bad` message sits mid-page so "skip and keep going" is distinguishable from "stop".
    @Test("spec:message-history/undecryptable-message-is-skipped")
    func skipsAnUndecryptableMessageAndKeepsGoing() async throws {
        let harness = try makeHarness()
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 5), text: "hello").serialized()
        let badCiphertext = Data("bad-ct".utf8)
        let good = backlogMessage(id: "m1", ciphertext: Data("good-ct".utf8).base64EncodedString(), cursor: "cur-1")
        let bad = backlogMessage(id: "m2", ciphertext: badCiphertext.base64EncodedString(), cursor: "cur-2")
        let trailing = backlogMessage(
            id: "m3", ciphertext: Data("trailing-ct".utf8).base64EncodedString(), cursor: "cur-3")
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [good, bad, trailing], hasMore: false)]),
            crypto: FakeMessageCrypto(decryptResult: content, failingCiphertexts: [badCiphertext]),
            repository: harness.repository, cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(harness.cursor.highWaterMark() == "cur-3")
        let stored = try harness.repository.loadThread(conversationId: Self.bobConversation).map(\.messageId)
        #expect(stored == ["m1", "m3"])
        #expect(outcome == .skippedUndecryptable(count: 1))
    }

    /// Live delivery and the backlog can race on one message: the live path decrypts and stores it
    /// first, so the backlog's decrypt then fails as a duplicate. That message was delivered, not
    /// lost, so it must not be counted (and reported) as undecryptable.
    @Test func aDecryptLostToTheLivePathIsNotCountedAsSkipped() async throws {
        let harness = try makeHarness()
        let message = backlogMessage(id: "m1", ciphertext: Data("ct".utf8).base64EncodedString(), cursor: "cur-1")
        let crypto = LiveRaceCrypto(repository: harness.repository, conversationId: Self.bobConversation)
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [message], hasMore: false)]),
            crypto: crypto, repository: harness.repository, cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(outcome == .completed)
        #expect(harness.cursor.highWaterMark() == "cur-1")
    }

    /// The invalid-base64 guard returns before `crypto.decrypt` is reached, so it is its own path to
    /// the same verdict: an unparsable message can never become parsable on a retry.
    @Test func skipsInvalidBase64Ciphertext() async throws {
        let harness = try makeHarness()
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 5), text: "hello").serialized()
        let invalid = backlogMessage(id: "m1", ciphertext: "!!!not-base64!!!", cursor: "cur-1")
        let good = backlogMessage(id: "m2", ciphertext: Data("good-ct".utf8).base64EncodedString(), cursor: "cur-2")
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [invalid, good], hasMore: false)]),
            crypto: FakeMessageCrypto(decryptResult: content),
            repository: harness.repository, cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(harness.cursor.highWaterMark() == "cur-2")
        #expect(try harness.repository.loadThread(conversationId: Self.bobConversation).map(\.messageId) == ["m2"])
        #expect(outcome == .skippedUndecryptable(count: 1))
    }

    /// Decryption succeeded, so the message key is already spent: plaintext that is not a valid
    /// `MessageContent` can never be recovered by retrying.
    @Test func skipsMalformedPlaintext() async throws {
        let harness = try makeHarness()
        let message = backlogMessage(id: "m1", ciphertext: Data("ct".utf8).base64EncodedString(), cursor: "cur-1")
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [message], hasMore: false)]),
            crypto: FakeMessageCrypto(decryptResult: Data("not-message-content".utf8)),
            repository: harness.repository, cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(harness.cursor.highWaterMark() == "cur-1")
        #expect(outcome == .skippedUndecryptable(count: 1))
    }

    /// Skips accumulate across pages, so the user is told the true number.
    @Test func countsSkippedMessagesAcrossPages() async throws {
        let harness = try makeHarness()
        let first = backlogMessage(id: "m1", ciphertext: "!!!", cursor: "cur-1")
        let second = backlogMessage(id: "m2", ciphertext: "???", cursor: "cur-2")
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [
                BacklogPage(messages: [first], hasMore: true),
                BacklogPage(messages: [second], hasMore: false)
            ]),
            crypto: FakeMessageCrypto(decryptResult: Data()),
            repository: harness.repository, cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(harness.cursor.highWaterMark() == "cur-2")
        #expect(outcome == .skippedUndecryptable(count: 2))
    }

    /// The message key is already spent once decrypt succeeds, so a transient write failure is
    /// retried on the spot rather than deferred to a sync that could no longer decrypt it.
    @Test func retriesATransientSaveFailureInPlace() async throws {
        let harness = try makeHarness()
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 5), text: "hello").serialized()
        let message = backlogMessage(id: "m1", ciphertext: Data("ct".utf8).base64EncodedString(), cursor: "cur-1")
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [message], hasMore: false)]),
            crypto: FakeMessageCrypto(decryptResult: content),
            repository: FlakySaveRepository(wrapping: harness.repository, failures: 1), cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(outcome == .completed)
        #expect(try harness.repository.loadThread(conversationId: Self.bobConversation).first?.body == "hello")
    }

    /// A local write failure is transient, unlike a decrypt failure, so it must stop without
    /// advancing — the next sync retries it rather than skipping a message the device could store.
    @Test("spec:message-history/persist-failure-stops-sync")
    func stopsAndDoesNotAdvanceWhenPersistingFails() async throws {
        let harness = try makeHarness()
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 5), text: "hello").serialized()
        let message = backlogMessage(id: "m1", ciphertext: Data("ct".utf8).base64EncodedString(), cursor: "cur-1")
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [message], hasMore: false)]),
            crypto: FakeMessageCrypto(decryptResult: content),
            repository: SaveThrowingRepository(), cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(harness.cursor.highWaterMark() == nil)
        #expect(outcome == .blocked)
    }

    /// If the cursor write silently fails (`GRDBBacklogCursor.advance` swallows write errors by
    /// design) or the server sends an empty `hasMore: true` page, the mark never moves — without a
    /// no-progress guard the loop would re-fetch the identical page forever. This asserts the sync
    /// stops after exactly one fetch instead of spinning.
    @Test func stopsAfterOneFetchWhenPageMakesNoProgress() async throws {
        let harness = try makeHarness()
        let client = FakeMessageHistoryClient(pages: [BacklogPage(messages: [], hasMore: true)])
        let sync = makeSync(
            client: client, crypto: FakeMessageCrypto(decryptResult: Data()),
            repository: harness.repository, cursor: harness.cursor)

        await sync.sync()

        #expect(client.requestedCursors.count == 1)
        #expect(harness.cursor.highWaterMark() == nil)
    }

    /// Without draining `hasMore` pages, a device with more than one page of backlog would silently
    /// stop after the first page and never see the rest of its history.
    @Test func continuesToNextPageWhenHasMoreAndCarriesAdvancedCursor() async throws {
        let harness = try makeHarness()
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 5), text: "hello").serialized()
        let first = BacklogMessage(
            messageId: "m1", fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: .normal,
            conversationId: Self.bobConversation, ciphertext: Data("ct1".utf8).base64EncodedString(), cursor: "cur-1")
        let second = BacklogMessage(
            messageId: "m2", fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: .normal,
            conversationId: Self.bobConversation, ciphertext: Data("ct2".utf8).base64EncodedString(), cursor: "cur-2")
        let client = FakeMessageHistoryClient(pages: [
            BacklogPage(messages: [first], hasMore: true),
            BacklogPage(messages: [second], hasMore: false)
        ])
        let sync = makeSync(
            client: client, crypto: FakeMessageCrypto(decryptResult: content),
            repository: harness.repository, cursor: harness.cursor)

        await sync.sync()

        #expect(harness.cursor.highWaterMark() == "cur-2")
        #expect(try harness.repository.loadThread(conversationId: Self.bobConversation).count == 2)
        #expect(client.requestedCursors == [nil, "cur-1"])
    }

    @Test func refusedPage_renewsAndContinues() async throws {
        let harness = try makeHarness()
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 5), text: "hi").serialized()
        let ciphertext = Data("ct".utf8).base64EncodedString()
        let client = FakeMessageHistoryClient(pages: [
            BacklogPage(messages: [backlogMessage(id: "m1", ciphertext: ciphertext, cursor: "cur-1")], hasMore: true),
            BacklogPage(messages: [backlogMessage(id: "m2", ciphertext: ciphertext, cursor: "cur-2")], hasMore: false)
        ], refusedRequest: 2)
        let crypto = FakeMessageCrypto(decryptResult: content)
        let sync = makeSync(client: client, crypto: crypto, repository: harness.repository, cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(outcome == .completed)
        #expect(client.requestedCursors == [nil, "cur-1", "cur-1"])
        #expect(client.accessTokens == ["access-old", "access-old", "access-new"])
        #expect(crypto.decryptCallCount == 2)
        let stored = try harness.repository.loadThread(conversationId: Self.bobConversation)
        #expect(stored.map(\.messageId).sorted() == ["m1", "m2"])
    }

    /// A fetch that never lands is a different story to tell the user than a message that cannot be
    /// opened, and neither may be swallowed.
    @Test func reportsUnreachableWhenTheBacklogCannotBeFetched() async throws {
        let harness = try makeHarness()
        let sync = BacklogSync(
            client: FailingMessageHistoryClient(), crypto: FakeMessageCrypto(decryptResult: Data()),
            repository: harness.repository, cursor: harness.cursor, mySub: Self.mySub,
            tokens: FakeAccessTokens())

        let outcome = await sync.sync().outcome

        #expect(outcome == .unreachable)
    }
}

// MARK: - Message ids in either case

extension BacklogSyncTests {
    /// Older installs sent ids in capitals, which live delivery repeats and the backlog returns in lower case.
    @Test("spec:message-history/stored-message-is-not-decrypted-again")
    func liveMessageServedAgainInLowercase_isNotDecryptedAgain() async throws {
        let harness = try makeHarness()
        let liveId = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
        try harness.repository.save(StoredMessage(
            messageId: liveId, conversationId: Self.bobConversation, peerSub: "bob",
            isMine: false, sentAt: Date(timeIntervalSince1970: 5), body: "arrived live", status: .sent))
        let served = backlogMessage(
            id: liveId.lowercased(), ciphertext: Data("ct".utf8).base64EncodedString(), cursor: "cur-1")
        let crypto = FakeMessageCrypto(decryptResult: Data(), failsEveryDecrypt: true)
        let sync = makeSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [served], hasMore: false)]),
            crypto: crypto, repository: harness.repository, cursor: harness.cursor)

        let outcome = await sync.sync().outcome

        #expect(crypto.decryptCallCount == 0)
        #expect(outcome == .completed)
        #expect(harness.cursor.highWaterMark() == "cur-1")
        #expect(try harness.repository.loadThread(conversationId: Self.bobConversation).count == 1)
    }
}
