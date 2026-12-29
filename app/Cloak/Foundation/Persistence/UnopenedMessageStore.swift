import Foundation
import GRDB

/// A message that arrived but cannot be opened.
struct UnopenedMessage: Equatable, Sendable {
    let messageId: String
    let peerSub: String
}

/// The record of messages that cannot be opened, and whether the user was told of each.
protocol UnopenedMessageStore: Sendable {
    /// Those the user was not told of, from `peerSub`, or from anyone when it is `nil`.
    func untold(from peerSub: String?) throws -> [UnopenedMessage]
    /// Records that the user was shown these, which also owes their confirmations.
    func markTold(_ messageIds: [String]) throws
    /// Drops the records of messages first noticed before `date`.
    func deleteNoticed(before date: Date) throws
}

/// Writes to `unopened_message` inside the caller's transaction.
enum UnopenedRows {
    /// Records a message that cannot be opened, and returns whether it is new.
    static func note(_ message: UnopenedMessage, at date: Date, in conn: Database) throws -> Bool {
        try conn.execute(sql: """
            INSERT OR IGNORE INTO unopened_message(message_id, peer_sub, noticed_at, is_told) VALUES (?, ?, ?, 0)
            """, arguments: [message.messageId.lowercased(), message.peerSub, date.timeIntervalSince1970])
        return conn.changesCount > 0
    }

    static func isTold(_ messageId: String, in conn: Database) throws -> Bool {
        try Bool.fetchOne(conn, sql: "SELECT is_told FROM unopened_message WHERE message_id = ?",
                          arguments: [messageId.lowercased()]) ?? false
    }

    static func remove(_ messageId: String, in conn: Database) throws {
        try conn.execute(sql: "DELETE FROM unopened_message WHERE message_id = ?",
                         arguments: [messageId.lowercased()])
    }

    static func createTable(in conn: Database) throws {
        // A row is kept for 30 days from when it was noticed (`deleteNoticed`), or until sign-out wipes it.
        try conn.execute(sql: """
            CREATE TABLE IF NOT EXISTS unopened_message(
                message_id TEXT PRIMARY KEY,
                peer_sub   TEXT    NOT NULL,
                noticed_at DOUBLE  NOT NULL,
                is_told    INTEGER NOT NULL
            )
            """)
    }
}

/// GRDB/SQLCipher-backed ``UnopenedMessageStore``, over the table that ``GRDBMessageRepository`` creates.
struct GRDBUnopenedMessageStore: UnopenedMessageStore {
    let database: DatabaseQueue

    func untold(from peerSub: String?) throws -> [UnopenedMessage] {
        try database.readUnlessClosed { conn in
            try Row.fetchAll(conn, sql: """
                SELECT message_id, peer_sub FROM unopened_message
                WHERE is_told = 0 AND (:peer IS NULL OR peer_sub = :peer)
                ORDER BY noticed_at, rowid
                """, arguments: ["peer": peerSub])
                .map { UnopenedMessage(messageId: $0["message_id"], peerSub: $0["peer_sub"]) }
        }
    }

    func markTold(_ messageIds: [String]) throws {
        try database.write { conn in
            for messageId in messageIds {
                try conn.execute(sql: "UPDATE unopened_message SET is_told = 1 WHERE message_id = ?",
                                 arguments: [messageId.lowercased()])
                try ConfirmationRows.add(messageId, in: conn)
            }
        }
    }

    func deleteNoticed(before date: Date) throws {
        try database.write { conn in
            try conn.execute(sql: "DELETE FROM unopened_message WHERE noticed_at < ?",
                             arguments: [date.timeIntervalSince1970])
        }
    }
}
