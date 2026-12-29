import Foundation
import GRDB
import Testing
@testable import Cloak

struct ExpiryStoreTests {
    private let first = Date(timeIntervalSince1970: 1_798_340_645.678901)
    private let later = Date(timeIntervalSince1970: 1_798_427_045.123456)

    private func emptyDatabase() throws -> DatabaseQueue {
        try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
    }

    /// One whole sync whose only page gives `expiredAt`.
    private func fetch(giving expiredAt: Date?, into store: LocalStore) async {
        let page = BacklogPage(messages: [], hasMore: false, messagesExpiredAt: expiredAt)
        let result = await BacklogSync(
            client: FakeMessageHistoryClient(pages: [page]), receiver: FakeMessageReceiver(store.messages),
            cursor: store.backlogCursor, confirmations: store.confirmations, expiry: store.expiry,
            tokens: FakeAccessTokens()
        ).sync()
        #expect(result.outcome == .completed)
    }

    @Test("spec:message-history/stored-history-causes-no-false-notice")
    func updatedInstall_takesTheFirstTimeAsTold() async throws {
        let database = try DatabaseUpgradeTests.databaseFromTheEarlierVersion()
        let store = try LocalStore(database: database)

        await fetch(giving: first, into: store)
        #expect(try store.expiry.untold() == nil)

        try store.confirmations.confirmed(try store.confirmations.pendingIds())
        await fetch(giving: first, into: store)
        #expect(try store.expiry.untold() == nil)

        await fetch(giving: later, into: store)
        #expect(try store.expiry.untold() == later)
    }

    /// The history can be confirmed and the app closed before any fetch after it.
    @Test func updatedInstall_relaunchedBeforeTheBaseline_stillTakesItAsTold() async throws {
        let database = try DatabaseUpgradeTests.databaseFromTheEarlierVersion()
        let store = try LocalStore(database: database)
        try store.confirmations.confirmed(try store.confirmations.pendingIds())

        let relaunched = try LocalStore(database: database)
        await fetch(giving: first, into: relaunched)

        #expect(try relaunched.expiry.untold() == nil)
    }

    @Test func updatedInstall_baselineGivesNoTime_theNextOneIsUntold() async throws {
        let database = try DatabaseUpgradeTests.databaseFromTheEarlierVersion()
        let store = try LocalStore(database: database)
        try store.confirmations.confirmed(try store.confirmations.pendingIds())

        await fetch(giving: nil, into: store)
        await fetch(giving: first, into: store)

        #expect(try store.expiry.untold() == first)
    }

    @Test func newInstall_firstTimeIsUntold() async throws {
        let store = try LocalStore(database: emptyDatabase())
        #expect(try store.expiry.untold() == nil)

        await fetch(giving: first, into: store)

        #expect(try store.expiry.untold() == first)
    }

    /// The first opening creates the table, so messages received afterwards do not make an install an updated one.
    @Test func newInstall_reopenedAfterReceiving_stillTellsItsFirstTime() async throws {
        let database = try emptyDatabase()
        try LocalStore(database: database).messages.save(StoredMessage(
            messageId: "m1", conversationId: "c", peerSub: "bob", isMine: false,
            sentAt: Date(timeIntervalSince1970: 5), body: "hello", status: .sent))

        let store = try LocalStore(database: database)
        await fetch(giving: first, into: store)

        #expect(try store.expiry.untold() == first)
    }

    @Test func toldTime_isNotToldAgain_evenAfterARelaunch_butALaterOneIs() async throws {
        let database = try emptyDatabase()
        let store = try LocalStore(database: database)
        await fetch(giving: first, into: store)
        try store.expiry.markTold(try #require(try store.expiry.untold()))

        let relaunched = try LocalStore(database: database)
        await fetch(giving: first, into: relaunched)
        #expect(try relaunched.expiry.untold() == nil)

        await fetch(giving: later, into: relaunched)
        #expect(try relaunched.expiry.untold() == later)
    }

    /// The server gives none after a new identity key, which does not undo a loss the user has yet to hear of.
    @Test func noTimeAfterAnUntoldOne_keepsIt() async throws {
        let store = try LocalStore(database: emptyDatabase())
        await fetch(giving: first, into: store)

        await fetch(giving: nil, into: store)

        #expect(try store.expiry.untold() == first)
    }
}
