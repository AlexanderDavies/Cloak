import Foundation
import GRDB
import Testing
@testable import Cloak

/// The conversation list's notice that messages for the user expired on the server.
@Suite(.timeLimit(.minutes(1))) @MainActor struct ExpiryNoticeTests {
    private let first = Date(timeIntervalSince1970: 1_798_340_645.678901)
    private let later = Date(timeIntervalSince1970: 1_798_427_045.123456)
    private let database: DatabaseQueue

    init() throws { database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass") }

    /// Alice's app from its launch, whose fetches give these times one after the other.
    private func launch(fetching times: Date?...) throws -> MessagingScenario {
        let receiver = FakeMessageReceiver(try GRDBMessageRepository(database: database))
        return try MessagingScenario(database: database, receiver: receiver, backlog: BacklogSync(
            client: FakeMessageHistoryClient(pages: times.map {
                BacklogPage(messages: [], hasMore: false, messagesExpiredAt: $0)
            }), receiver: receiver, cursor: try GRDBBacklogCursor(database: database),
            confirmations: GRDBConfirmationStore(database: database), expiry: GRDBExpiryStore(database: database),
            tokens: FakeAccessTokens()))
    }

    @Test("spec:message-history/expiry-is-told-once")
    func newExpiry_isToldOnce() async throws {
        let test = try launch(fetching: first, first, first)
        let list = test.openList()
        #expect(!list.showsExpiryNotice)

        await test.fetch()
        #expect(list.showsExpiryNotice)
        await test.pass(.seconds(1))
        await test.fetch()
        #expect(list.showsExpiryNotice)

        list.screenLeft()
        await test.fetch()
        #expect(!list.showsExpiryNotice)

        let relaunched = try launch(fetching: first)
        let itsList = relaunched.openList()
        await relaunched.fetch()
        #expect(!itsList.showsExpiryNotice)
    }

    @Test("spec:message-history/later-expiry-is-told-again")
    func laterExpiry_isToldAgain() async throws {
        let test = try launch(fetching: first, later)
        let list = test.openList()
        await test.fetch()
        await test.pass(.seconds(1))
        list.screenLeft()
        #expect(!list.showsExpiryNotice)

        await test.fetch()

        #expect(list.showsExpiryNotice)
        await test.pass(.seconds(1))
        #expect(try test.expiry.untold() == nil)
    }

    /// As when the list is scrolled down: its row is above the visible part.
    @Test func noticeOutOfSight_isNotUsedUp() async throws {
        let test = try launch(fetching: first)
        let list = test.openList()
        list.expiryNoticeChanged(isVisible: false)
        await test.fetch()
        await test.pass(.seconds(3))
        #expect(try test.expiry.untold() == first)

        list.screenLeft()
        #expect(!list.showsExpiryNotice)
        list.screenChanged(isInFront: true)
        #expect(list.showsExpiryNotice)

        list.expiryNoticeChanged(isVisible: true)
        await test.pass(.milliseconds(900))
        #expect(try test.expiry.untold() == first)
        await test.pass(.milliseconds(100))
        #expect(try test.expiry.untold() == nil)
    }

    /// The user has seen only the notice of the first one for a second.
    @Test func laterExpiryDuringTheSecond_needsItsOwn() async throws {
        let test = try launch(fetching: first, later)
        let list = test.openList()
        await test.fetch()
        await test.pass(.milliseconds(500))
        await test.fetch()

        await test.pass(.milliseconds(500))
        #expect(try test.expiry.untold() == later)

        await test.pass(.milliseconds(500))
        #expect(try test.expiry.untold() == nil)
        #expect(list.showsExpiryNotice)
    }

    @Test func listNotInFront_isNotTold() async throws {
        let test = try launch(fetching: first)
        let list = test.openList()
        list.screenChanged(isInFront: false)

        await test.fetch()
        #expect(!list.showsExpiryNotice)
        #expect(try test.expiry.untold() == first)

        test.isAppInFront = { false }
        list.screenChanged(isInFront: true)
        #expect(!list.showsExpiryNotice)
        #expect(try test.expiry.untold() == first)

        test.isAppInFront = { true }
        list.screenChanged(isInFront: true)
        #expect(list.showsExpiryNotice)
        await test.pass(.seconds(1))
        #expect(try test.expiry.untold() == nil)
    }

    @Test func markingToldFails_keepsTheNotice_andIsTriedAgain() async throws {
        let test = try launch(fetching: first)
        let list = test.openList()
        await test.fetch()
        await test.pass(.seconds(1))
        list.screenLeft()
        try test.expiry.note(later, isBaseline: true)
        try await database.write {
            try $0.execute(sql: """
                CREATE TRIGGER refuse BEFORE UPDATE OF told_at ON expiry BEGIN SELECT RAISE(ABORT, 'refused'); END
                """)
        }

        await test.fetch()
        await test.pass(.seconds(1))
        #expect(list.showsExpiryNotice)
        #expect(try test.expiry.untold() == later)

        try await database.write { try $0.execute(sql: "DROP TRIGGER refuse") }
        await test.fetch()
        await test.pass(.seconds(1))
        #expect(list.showsExpiryNotice)
        #expect(try test.expiry.untold() == nil)
    }
}
