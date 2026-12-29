import Foundation
import GRDB
import Testing
@testable import Cloak

/// The messages that arrived but cannot be opened, and whether the user was told of each.
struct UnopenedMessageStoreTests {
    private let database: DatabaseQueue
    private let store: GRDBUnopenedMessageStore
    private let confirmations: GRDBConfirmationStore

    init() throws {
        database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
        _ = try GRDBMessageRepository(database: database)
        store = GRDBUnopenedMessageStore(database: database)
        confirmations = GRDBConfirmationStore(database: database)
    }

    @discardableResult
    private func note(_ id: String, from peer: String = "bob", at seconds: TimeInterval = 100) throws -> Bool {
        try database.write { conn in
            try UnopenedRows.note(UnopenedMessage(messageId: id, peerSub: peer),
                                  at: Date(timeIntervalSince1970: seconds), in: conn)
        }
    }

    @Test func note_sameIdAgain_isNotNew() throws {
        #expect(try note("ABC-1"))
        #expect(try note("abc-1") == false)

        #expect(try store.untold(from: nil) == [UnopenedMessage(messageId: "abc-1", peerSub: "bob")])
    }

    @Test func untold_fromOnePeer_leavesOutTheOthers() throws {
        try note("b1", from: "bob")
        try note("c1", from: "carol")

        #expect(try store.untold(from: "bob").map(\.messageId) == ["b1"])
        #expect(try store.untold(from: nil).map(\.messageId) == ["b1", "c1"])
    }

    @Test func note_alone_queuesNoConfirmation() throws {
        try note("m1")

        #expect(try confirmations.pending(limit: 200).isEmpty)
    }

    @Test func markTold_someIds_queuesExactlyThoseConfirmations() throws {
        try note("m1")
        try note("m2")
        try note("m3")

        try store.markTold(["M1", "m3"])

        #expect(try confirmations.pending(limit: 200) == ["m1", "m3"])
        #expect(try confirmations.hasUnconfirmedHistory() == false)
        #expect(try store.untold(from: nil).map(\.messageId) == ["m2"])
        // Still recorded, so it is not news when it arrives again.
        #expect(try note("m1") == false)
    }

    @Test func markTold_confirmationCannotBeQueued_staysUntold() throws {
        try note("m1")
        try database.write { try $0.execute(sql: "DROP TABLE pending_confirmation") }

        #expect(throws: DatabaseError.self) { try store.markTold(["m1"]) }

        #expect(try store.untold(from: nil).map(\.messageId) == ["m1"])
    }

    @Test func remove_messageOpenedAfterAll_dropsItsRecord() throws {
        try note("m1")

        try database.write { try UnopenedRows.remove("M1", in: $0) }

        #expect(try store.untold(from: nil).isEmpty)
    }

    @Test func deleteNoticed_beforeADate_dropsOnlyTheOlderRecords() throws {
        try note("old", at: 99)
        try note("kept", at: 100)

        try store.deleteNoticed(before: Date(timeIntervalSince1970: 100))

        #expect(try store.untold(from: nil).map(\.messageId) == ["kept"])
    }

    @Test func databaseClosed_readThrows() throws {
        try database.close()

        #expect(throws: DatabaseError.self) { try store.untold(from: nil) }
    }
}
