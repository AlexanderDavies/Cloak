import Foundation
import GRDB
import Testing
@testable import Cloak

/// The confirmations still owed to the server.
struct ConfirmationStoreTests {
    private let database: DatabaseQueue
    private let store: GRDBConfirmationStore

    init() throws {
        database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
        _ = try GRDBMessageRepository(database: database)
        store = GRDBConfirmationStore(database: database)
    }

    private func add(_ ids: String...) throws {
        try database.write { conn in
            for id in ids { try ConfirmationRows.add(id, in: conn) }
        }
    }

    private func addHistory(_ id: String) throws {
        try database.write { conn in
            try conn.execute(sql: "INSERT INTO pending_confirmation(message_id, is_history) VALUES (?, 1)",
                             arguments: [id])
        }
    }

    @Test func pending_historyAndNewer_givesHistoryFirstUpToTheLimit() throws {
        try add("NEW-1", "new-2")
        try addHistory("earlier")

        #expect(try store.pendingIds(limit: 2) == ["earlier", "new-1"])
        #expect(try store.pendingIds() == ["earlier", "new-1", "new-2"])
    }

    @Test func add_sameIdInEitherCase_isOneRowCountingItsCopies() throws {
        try add("abc-1", "ABC-1")

        #expect(try store.pending(limit: 200) == [PendingConfirmation(messageId: "abc-1", copies: 2)])
    }

    @Test func add_historyIdAgain_keepsItsPlaceInTheHistory() throws {
        try add("new")
        try addHistory("earlier")

        try add("earlier")

        #expect(try store.pendingIds() == ["earlier", "new"])
        #expect(try store.hasUnconfirmedHistory())
    }

    @Test func remove_queuedAgainSinceItWasRead_staysUntilReadAgain() throws {
        try add("m1", "m2")
        let read = try store.pending(limit: 200)
        try add("M1")

        try store.remove(read)

        #expect(try store.pending(limit: 200) == [PendingConfirmation(messageId: "m1", copies: 2)])
        try store.remove(try store.pending(limit: 200))
        #expect(try store.pending(limit: 200).isEmpty)
    }

    @Test func remove_confirmedIds_leavesTheOthers() throws {
        try add("m1", "m2", "m3")

        try store.confirmed(["M1", "m3"])

        #expect(try store.pendingIds() == ["m2"])
    }

    @Test func hasUnconfirmedHistory_followsTheHistoryRows() throws {
        try add("new")
        #expect(try store.hasUnconfirmedHistory() == false)
        try addHistory("earlier")
        #expect(try store.hasUnconfirmedHistory())

        try store.confirmed(["earlier"])

        #expect(try store.hasUnconfirmedHistory() == false)
    }

    @Test func databaseClosed_readsThrow() throws {
        try database.close()

        #expect(throws: DatabaseError.self) { try store.pendingIds() }
        #expect(throws: DatabaseError.self) { try store.hasUnconfirmedHistory() }
    }
}
