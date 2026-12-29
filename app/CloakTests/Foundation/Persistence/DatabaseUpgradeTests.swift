import Foundation
import GRDB
import Testing
@testable import Cloak

/// Opening a database written by the version before the outgoing queue and confirmations.
struct DatabaseUpgradeTests {
    static func databaseFromTheEarlierVersion() throws -> DatabaseQueue {
        let database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
        try database.write { conn in
            try conn.execute(sql: """
                CREATE TABLE message(
                    message_id      TEXT PRIMARY KEY,
                    conversation_id TEXT    NOT NULL,
                    peer_sub        TEXT    NOT NULL,
                    is_mine         INTEGER NOT NULL,
                    sent_at         DOUBLE  NOT NULL,
                    body            TEXT    NOT NULL,
                    status          TEXT    NOT NULL
                );
                INSERT INTO message VALUES
                    ('RECEIVED-1', 'c1', 'bob', 0, 10, 'one', 'sent'),
                    ('received-2', 'c1', 'bob', 0, 20, 'two', 'sent'),
                    ('sending', 'c1', 'bob', 1, 30, 'three', 'sending'),
                    ('failed', 'c1', 'bob', 1, 40, 'four', 'failed'),
                    ('sent', 'c1', 'bob', 1, 50, 'five', 'sent');
                """)
        }
        return database
    }

    @Test func earlierDatabase_openedTwice_owesReceivedMessagesAndQueuesTheSendingOneOnce() throws {
        let database = try Self.databaseFromTheEarlierVersion()

        _ = try LocalStore(database: database)
        let store = try LocalStore(database: database)

        #expect(try store.confirmations.pending(limit: 200) == ["received-1", "received-2"])
        #expect(try store.confirmations.hasUnconfirmedHistory())
        #expect(try store.messages.queued() == [QueuedMessage(
            messageId: "sending", peerSub: "bob", text: "three",
            sentAt: Date(timeIntervalSince1970: 30), queuedAt: Date(timeIntervalSince1970: 30), tries: 0)])
        #expect(try store.messages.loadThread(conversationId: "c1").count == 5)

        try store.confirmations.remove(["received-1", "received-2"])
        let reopened = try LocalStore(database: database)

        #expect(try reopened.confirmations.pending(limit: 200).isEmpty)
        #expect(try reopened.confirmations.hasUnconfirmedHistory() == false)
    }

    /// Two builds ago ids were sent in capitals, so one message may be stored in both forms.
    @Test func earlierDatabase_oneIdInBothCases_isOwedOnce() throws {
        let database = try Self.databaseFromTheEarlierVersion()
        try database.write {
            try $0.execute(sql: "INSERT INTO message VALUES ('received-1', 'c1', 'bob', 0, 10, 'one', 'sent')")
        }

        let store = try LocalStore(database: database)

        #expect(try store.confirmations.pending(limit: 200) == ["received-1", "received-2"])
    }
}
