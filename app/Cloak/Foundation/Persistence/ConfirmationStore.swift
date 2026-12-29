import Foundation
import GRDB

/// One confirmation owed to the server.
struct PendingConfirmation: Equatable, Sendable {
    /// Its row's number, never used again: the same message queued after this was dropped is another one.
    let id: Int64
    let messageId: String
    /// How often it has been queued. More than when it was read means another copy arrived since, which the request
    /// made then may not cover.
    let copies: Int
}

/// The confirmations owed to the server: it keeps a message until this app confirms having it.
protocol ConfirmationStore: Sendable {
    /// Message ids in lower case, those of earlier history first.
    func pending(limit: Int) throws -> [PendingConfirmation]
    /// Removes those not queued again since they were read.
    func remove(_ confirmations: [PendingConfirmation]) throws
    /// Whether none of them has been removed or dropped since it was read. One queued again is still owed.
    func stillOwes(_ confirmations: [PendingConfirmation]) throws -> Bool
    /// Whether any message stored before confirmations existed is still unconfirmed.
    func hasUnconfirmedHistory() throws -> Bool
}

/// Writes to `pending_confirmation` inside the caller's transaction, so that a confirmation is owed exactly when what
/// it confirms is stored.
enum ConfirmationRows {
    static func add(_ messageId: String, in conn: Database) throws {
        try conn.execute(sql: """
            INSERT INTO pending_confirmation(message_id, is_history) VALUES (?, 0)
                ON CONFLICT(message_id) DO UPDATE SET copies = copies + 1
            """, arguments: [messageId.lowercased()])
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
        // A row is kept until the server has answered for every copy of it, a new identity key or sign-out.
        try conn.execute(sql: """
            CREATE TABLE pending_confirmation(
                id INTEGER PRIMARY KEY AUTOINCREMENT, message_id TEXT NOT NULL UNIQUE, is_history INTEGER NOT NULL,
                copies INTEGER NOT NULL DEFAULT 1);
            INSERT OR IGNORE INTO pending_confirmation(message_id, is_history)
                SELECT lower(message_id), 1 FROM message WHERE is_mine = 0 ORDER BY sent_at, message_id;
            """)
    }
}

/// GRDB/SQLCipher-backed ``ConfirmationStore``, over the table that ``GRDBMessageRepository`` creates.
struct GRDBConfirmationStore: ConfirmationStore {
    let database: DatabaseQueue

    func pending(limit: Int) throws -> [PendingConfirmation] {
        try database.readUnlessClosed { conn in
            try Row.fetchAll(conn, sql: """
                SELECT id, message_id, copies FROM pending_confirmation ORDER BY is_history DESC, id LIMIT ?
                """, arguments: [limit])
                .map { PendingConfirmation(id: $0["id"], messageId: $0["message_id"], copies: $0["copies"]) }
        }
    }

    func remove(_ confirmations: [PendingConfirmation]) throws {
        try database.write { conn in
            for confirmation in confirmations {
                try conn.execute(sql: "DELETE FROM pending_confirmation WHERE id = ? AND copies = ?",
                                 arguments: [confirmation.id, confirmation.copies])
            }
        }
    }

    func stillOwes(_ confirmations: [PendingConfirmation]) throws -> Bool {
        try database.readUnlessClosed { conn in
            try confirmations.allSatisfy { confirmation in
                try Bool.fetchOne(conn, sql: "SELECT EXISTS(SELECT 1 FROM pending_confirmation WHERE id = ?)",
                                  arguments: [confirmation.id]) ?? false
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
