import Foundation
import GRDB
import Testing
@testable import Cloak

/// Pulling the backlog into real libsignal stores and a real encrypted database. Bob writes to Alice, who syncs.
@Suite struct BacklogSyncTests {
    private let phone: ReceivingPhone
    private let cursor: GRDBBacklogCursor

    init() throws {
        phone = try ReceivingPhone()
        cursor = try GRDBBacklogCursor(database: phone.alice.database)
    }

    private func sync(
        _ client: any MessageHistoryClient, confirmations: any ConfirmationStore = FakeHistoryConfirmations(),
        expiry: any ExpiryStore = FakeExpiryStore()
    ) async -> BacklogSyncOutcome {
        await BacklogSync(
            client: client, receiver: phone.receiver, cursor: cursor, confirmations: confirmations, expiry: expiry,
            tokens: FakeAccessTokens()
        ).sync().outcome
    }

    /// Syncs one page, which is also the last.
    private func sync(_ messages: BacklogMessage...) async -> BacklogSyncOutcome {
        await sync(FakeMessageHistoryClient(pages: [BacklogPage(messages: messages, hasMore: false)]))
    }

    private func bobWrites(_ text: String, id: String, cursor: String) throws -> BacklogMessage {
        BacklogMessage(try phone.bobWrites(text, id: id), cursor: cursor)
    }

    private func unreadable(id: String, cursor: String, ciphertext: String = "!!!not-base64!!!") -> BacklogMessage {
        BacklogMessage(
            ReceivedMessage(messageId: id, senderSub: "bob", senderDeviceId: 1, type: .normal, ciphertext: ciphertext),
            cursor: cursor)
    }

    private func untoldIds() throws -> [String] { try phone.unopened.untold(from: nil).map(\.messageId) }

    @Test("spec:message-history/backlog-is-decrypted-persisted-and-the-cursor-advanced")
    func newMessages_areDecryptedAndStored_andTheCursorAdvances() async throws {
        let outcome = await sync(
            try bobWrites("hello", id: "m1", cursor: "cur-1"), try bobWrites("again", id: "m2", cursor: "cur-2"))

        #expect(outcome == .completed)
        #expect(try phone.stored().map(\.body) == ["hello", "again"])
        #expect(cursor.highWaterMark() == "cur-2")
    }

    /// Live delivery stores a message without touching the cursor, so the server serves it again. Its key is spent:
    /// decrypting it would fail and record it as unopened.
    @Test("spec:message-history/stored-message-is-not-decrypted-again")
    func messageStoredLive_isNotDecryptedAgain_andTheCursorAdvances() async throws {
        let live = try phone.bobWrites("arrived live", id: "live-1")
        try phone.expectSaved(live, "arrived live")

        let outcome = await sync(BacklogMessage(live, cursor: "cur-1"))

        #expect(outcome == .completed)
        #expect(cursor.highWaterMark() == "cur-1")
        #expect(try phone.stored().map(\.body) == ["arrived live"])
        #expect(try untoldIds().isEmpty)
    }

    /// Older installs sent ids in capitals, which live delivery repeats and the backlog returns in lower case.
    @Test("spec:message-history/stored-message-is-not-decrypted-again")
    func liveMessageServedAgainInLowercase_isNotDecryptedAgain() async throws {
        let live = try phone.bobWrites("arrived live", id: "6F9619FF-8B86-D011-B42D-00C04FC964FF")
        #expect(try phone.receiver.receive(live) != .unopenable)
        let served = ReceivedMessage(
            messageId: live.messageId.lowercased(), senderSub: "bob", senderDeviceId: 1, type: live.type,
            ciphertext: live.ciphertext)

        let outcome = await sync(BacklogMessage(served, cursor: "cur-1"))

        #expect(outcome == .completed)
        #expect(cursor.highWaterMark() == "cur-1")
        #expect(try phone.stored().count == 1)
        #expect(try untoldIds().isEmpty)
    }

    /// The server's `conversationId` is not trusted as the local history key: a wrong value would
    /// file the message under a conversation no screen can ever query.
    @Test func wrongConversationIdFromTheServer_isIgnored() async throws {
        let message = try bobWrites("hello", id: "m1", cursor: "cur-1")
        #expect(message.conversationId == BacklogMessage.wrongConversationId)

        _ = await sync(message)

        #expect(try phone.stored().map(\.body) == ["hello"])
        #expect(try phone.messages.loadThread(conversationId: message.conversationId).isEmpty)
    }

    /// Holding the cursor on a message that can never be opened would wedge every later message behind it. The bad one
    /// sits mid-page, so "skip and keep going" is distinguishable from "stop".
    @Test("spec:message-history/undecryptable-message-is-skipped")
    func undecryptableMessage_isSkippedAndCounted_andTheSyncGoesOn() async throws {
        let outcome = await sync(
            try bobWrites("first", id: "m1", cursor: "cur-1"),
            BacklogMessage(try phone.tampered(id: "m2"), cursor: "cur-2"),
            try bobWrites("last", id: "m3", cursor: "cur-3"))

        #expect(outcome == .completed)
        #expect(cursor.highWaterMark() == "cur-3")
        #expect(try phone.stored().map(\.body) == ["first", "last"])
        #expect(try untoldIds() == ["m2"])
    }

    @Test func invalidBase64_isSkippedAndCounted() async throws {
        let outcome = await sync(
            unreadable(id: "m1", cursor: "cur-1"), try bobWrites("good", id: "m2", cursor: "cur-2"))

        #expect(outcome == .completed)
        #expect(cursor.highWaterMark() == "cur-2")
        #expect(try phone.stored().map(\.body) == ["good"])
        #expect(try untoldIds() == ["m1"])
    }

    @Test func malformedPlaintext_isSkippedAndCounted() async throws {
        let payload = try phone.bob.encrypt("not message content", to: "alice")

        let outcome = await sync(BacklogMessage(ReceivedMessage(payload, id: "m1"), cursor: "cur-1"))

        #expect(outcome == .completed)
        #expect(cursor.highWaterMark() == "cur-1")
        #expect(try untoldIds() == ["m1"])
    }

    @Test func skippedMessages_areCountedAcrossPages() async throws {
        let outcome = await sync(FakeMessageHistoryClient(pages: [
            BacklogPage(messages: [unreadable(id: "m1", cursor: "cur-1")], hasMore: true),
            BacklogPage(messages: [unreadable(id: "m2", cursor: "cur-2", ciphertext: "AQID")], hasMore: false)
        ]))

        #expect(outcome == .completed)
        #expect(cursor.highWaterMark() == "cur-2")
        #expect(try untoldIds() == ["m1", "m2"])
    }

    // MARK: - The store fails

    @Test("spec:message-history/persist-failure-stops-sync")
    func persistFailure_stopsTheSync_andTheNextOneStoresEverything() async throws {
        let messages = [
            try bobWrites("first", id: "m1", cursor: "cur-1"), try bobWrites("second", id: "m2", cursor: "cur-2")
        ]
        try phone.refuse("INSERT ON message WHEN NEW.message_id = 'm2'")

        #expect(await sync(messages[0], messages[1]) == .blocked)

        #expect(cursor.highWaterMark() == "cur-1")
        #expect(try phone.stored().map(\.body) == ["first"])
        #expect(try untoldIds().isEmpty)

        try phone.stopRefusing()
        #expect(await sync(messages[1]) == .completed)
        #expect(cursor.highWaterMark() == "cur-2")
        #expect(try phone.stored().map(\.body) == ["first", "second"])
    }

    /// Skipping would lose a message that this device may be able to store later.
    @Test func dedupeCheckFails_stopsTheSync() async throws {
        let message = try bobWrites("hello", id: "m1", cursor: "cur-1")
        try phone.execute("ALTER TABLE message RENAME TO message_away")

        #expect(await sync(message) == .blocked)

        #expect(cursor.highWaterMark() == nil)
        #expect(try untoldIds().isEmpty)
    }

    // MARK: - The expiry time

    private let expiredAt = Date(timeIntervalSince1970: 1_000)

    private func page(expiredAt: Date?, hasMore: Bool = false, cursor: String = "cur-1") -> BacklogPage {
        BacklogPage(
            messages: [unreadable(id: cursor, cursor: cursor)], hasMore: hasMore, messagesExpiredAt: expiredAt)
    }

    @Test(arguments: [false, true])
    func completedSync_notesTheTimeOfTheLastPageOnly(historyPending: Bool) async {
        let expiry = FakeExpiryStore()
        let client = FakeMessageHistoryClient(pages: [
            page(expiredAt: .distantPast, hasMore: true),
            page(expiredAt: expiredAt, cursor: "cur-2")
        ])

        _ = await sync(
            client, confirmations: FakeHistoryConfirmations(hasUnconfirmedHistory: historyPending), expiry: expiry)

        #expect(expiry.notes == [.init(expiredAt: expiredAt, isBaseline: !historyPending)])
    }

    /// The server may have answered before it got the last of the history's confirmations.
    @Test func historyConfirmedDuringTheFetch_isNotABaseline() async {
        let confirmations = FakeHistoryConfirmations(hasUnconfirmedHistory: true)
        let expiry = FakeExpiryStore()
        let client = FakeMessageHistoryClient(
            pages: [page(expiredAt: expiredAt)],
            onFetch: { confirmations.setHasUnconfirmedHistory(false) })

        _ = await sync(client, confirmations: confirmations, expiry: expiry)

        #expect(expiry.notes == [.init(expiredAt: expiredAt, isBaseline: false)])
    }

    @Test func syncStoppedBeforeTheLastPage_notesNothing() async throws {
        let expiry = FakeExpiryStore()
        try phone.refuse("INSERT ON unopened_message")

        #expect(await sync(
            FakeMessageHistoryClient(pages: [page(expiredAt: expiredAt)]), expiry: expiry) == .blocked)

        #expect(expiry.notes.isEmpty)
    }

    @Test func historyCannotBeRead_isBlocked_andNothingIsFetched() async {
        let confirmations = FakeHistoryConfirmations()
        confirmations.failReads()
        let client = FakeMessageHistoryClient(pages: [page(expiredAt: expiredAt)])

        #expect(await sync(client, confirmations: confirmations) == .blocked)

        #expect(client.requestedCursors.isEmpty)
    }

    /// The flag about earlier messages waits for a sync that completes, or nobody would be told.
    @Test func timeCannotBeSaved_isBlocked_andTheEarlierMessagesAreStillToBeExplained() async {
        let expiry = FakeExpiryStore()
        expiry.failNotes()

        #expect(await sync(FakeMessageHistoryClient(pages: [page(expiredAt: expiredAt)]), expiry: expiry) == .blocked)

        #expect(!cursor.isToldAboutEarlierMessages())
    }

    // MARK: - Pages

    /// If the cursor write silently fails (`GRDBBacklogCursor.advance` swallows write errors by
    /// design) or the server sends an empty `hasMore: true` page, the mark never moves — without a
    /// no-progress guard the loop would re-fetch the identical page forever.
    @Test func pageWithoutProgress_isFetchedOnce() async {
        let client = FakeMessageHistoryClient(pages: [BacklogPage(messages: [], hasMore: true)])

        #expect(await sync(client) == .completed)

        #expect(client.requestedCursors.count == 1)
        #expect(cursor.highWaterMark() == nil)
    }

    /// The mark is where it was, so the pages that follow cannot be asked for. Nor is the sync over: saying so would
    /// use up the one explanation of earlier messages.
    @Test(arguments: [true, false])
    func cursorCannotBeSaved_isBlocked(hasMore: Bool) async throws {
        let expiry = FakeExpiryStore()
        let client = FakeMessageHistoryClient(pages: [BacklogPage(
            messages: [try bobWrites("one", id: "m1", cursor: "cur-1")], hasMore: hasMore,
            hasMessagesForEarlierKeys: true)])
        try phone.refuse("INSERT ON backlog_cursor")

        #expect(await sync(client, expiry: expiry) == .blocked)

        #expect(client.requestedCursors.count == 1)
        #expect(expiry.notes.isEmpty)
        #expect(!cursor.isToldAboutEarlierMessages())
    }

    @Test func moreThanOnePage_isFetchedWithTheAdvancedCursor() async throws {
        let client = FakeMessageHistoryClient(pages: [
            BacklogPage(messages: [try bobWrites("one", id: "m1", cursor: "cur-1")], hasMore: true),
            BacklogPage(messages: [try bobWrites("two", id: "m2", cursor: "cur-2")], hasMore: false)
        ])

        _ = await sync(client)

        #expect(cursor.highWaterMark() == "cur-2")
        #expect(try phone.stored().map(\.body) == ["one", "two"])
        #expect(client.requestedCursors == [nil, "cur-1"])
    }

    @Test func refusedPage_renewsAndContinues() async throws {
        let client = FakeMessageHistoryClient(pages: [
            BacklogPage(messages: [try bobWrites("one", id: "m1", cursor: "cur-1")], hasMore: true),
            BacklogPage(messages: [try bobWrites("two", id: "m2", cursor: "cur-2")], hasMore: false)
        ], refusedRequest: 2)

        let outcome = await sync(client)

        #expect(outcome == .completed)
        #expect(client.requestedCursors == [nil, "cur-1", "cur-1"])
        #expect(client.accessTokens == ["access-old", "access-old", "access-new"])
        #expect(try phone.stored().map(\.body) == ["one", "two"])
    }

    /// A fetch that never lands is a different story to tell the user than a message that cannot be
    /// opened, and neither may be swallowed.
    @Test func backlogCannotBeFetched_isUnreachable() async {
        #expect(await sync(FailingMessageHistoryClient()) == .unreachable)
    }

    /// The second request is refused, and the token cannot be renewed.
    @Test func laterPageCannotBeFetched_isLoggedWithItsKind_andTheFirstPageIsKept() async throws {
        let client = FakeMessageHistoryClient(pages: [
            BacklogPage(messages: [try bobWrites("secret words", id: "m1", cursor: "cur-1")], hasMore: true)
        ], refusedRequest: 2)
        let start = Date()

        let result = await BacklogSync(
            client: client, receiver: phone.receiver, cursor: cursor, confirmations: FakeHistoryConfirmations(),
            expiry: FakeExpiryStore(), tokens: EndedSignIn()
        ).sync()

        #expect(result.outcome == .unreachable)
        #expect(cursor.highWaterMark() == "cur-1")
        // Other suites log to this category at the same time, but none of them ends a sign-in.
        let kind = Log.kind(of: RenewalError.rejected)
        #expect(try logged(category: "backlog", since: start).contains("Backlog fetch failed page=2 \(kind)"))
    }
}

/// Its token is refused, and so is the renewal.
private struct EndedSignIn: AccessTokens {
    func token() async throws -> String { "ended" }
    func token(replacing refused: String) async throws -> String { throw RenewalError.rejected }
}

private extension BacklogMessage {
    static let wrongConversationId = "not-the-real-conversation-id"

    init(_ message: ReceivedMessage, cursor: String) {
        self.init(
            messageId: message.messageId, fromSub: message.senderSub, fromDeviceId: message.senderDeviceId,
            toDeviceId: 1, messageType: message.type, conversationId: Self.wrongConversationId,
            ciphertext: message.ciphertext, cursor: cursor)
    }
}
