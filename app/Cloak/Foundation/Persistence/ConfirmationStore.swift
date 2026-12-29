import Foundation
import GRDB

/// The confirmations owed to the server: it keeps a message until this app confirms having it.
protocol ConfirmationStore: Sendable {
    /// Message ids in lower case, those of earlier history first.
    func pending(limit: Int) throws -> [String]
    func remove(_ messageIds: [String]) throws
    /// Whether any message stored before confirmations existed is still unconfirmed.
    func hasUnconfirmedHistory() throws -> Bool
}

/// Writes to `pending_confirmation` inside the caller's transaction, so that a confirmation is owed exactly when what
/// it confirms is stored.
enum ConfirmationRows {
    static func add(_ messageId: String, in conn: Database) throws {
        try conn.execute(sql: "INSERT OR IGNORE INTO pending_confirmation(message_id, is_history) VALUES (?, 0)",
                         arguments: [messageId.lowercased()])
    }

    /// Does nothing when the table has not been created yet, as nothing is owed then.
    static func removeAll(in conn: Database) throws {
        guard try conn.tableExists("pending_confirmation") else { return }
        try conn.execute(sql: "DELETE FROM pending_confirmation")
    }

    /// Creates the table if it is missing. Creating it also owes a confirmation, as history, for every message already
    /// received. Needs the `message` table.
    static func createTable(in conn: Database) throws {
        guard try !conn.tableExists("pending_confirmation") else { return }
        // A row is kept until the server has answered the confirmation, a new identity key or sign-out.
        try conn.execute(sql: """
            CREATE TABLE pending_confirmation(message_id TEXT PRIMARY KEY, is_history INTEGER NOT NULL);
            INSERT OR IGNORE INTO pending_confirmation(message_id, is_history)
                SELECT lower(message_id), 1 FROM message WHERE is_mine = 0 ORDER BY sent_at, message_id;
            """)
    }
}

/// GRDB/SQLCipher-backed ``ConfirmationStore``, over the table that ``GRDBMessageRepository`` creates.
struct GRDBConfirmationStore: ConfirmationStore {
    let database: DatabaseQueue

    func pending(limit: Int) throws -> [String] {
        try database.readUnlessClosed { conn in
            try String.fetchAll(conn, sql: """
                SELECT message_id FROM pending_confirmation ORDER BY is_history DESC, rowid LIMIT ?
                """, arguments: [limit])
        }
    }

    func remove(_ messageIds: [String]) throws {
        try database.write { conn in
            for messageId in messageIds {
                try conn.execute(sql: "DELETE FROM pending_confirmation WHERE message_id = ?",
                                 arguments: [messageId.lowercased()])
            }
        }
    }

    func hasUnconfirmedHistory() throws -> Bool {
        try database.readUnlessClosed { conn in
            try Bool.fetchOne(conn, sql: "SELECT EXISTS(SELECT 1 FROM pending_confirmation WHERE is_history = 1)")
                ?? false
        }
    }
}
