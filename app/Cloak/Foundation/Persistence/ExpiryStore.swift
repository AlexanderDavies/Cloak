import Foundation
import GRDB

/// When the server last deleted a message for this user that was never delivered, and which such time the user was
/// told of.
protocol ExpiryStore: Sendable {
    /// Takes the time a completed fetch gave. isBaseline: this fetch began after the earlier history was confirmed.
    func note(_ expiredAt: Date?, isBaseline: Bool) throws
    /// The time the user is to be told about, if there is one.
    func untold() throws -> Date?
    func markTold(_ expiredAt: Date) throws
}

/// Creates the `expiry` table inside the caller's transaction.
enum ExpiryRows {
    /// Creates the table if it is missing. A database that holds received messages then awaits a baseline: the time the
    /// server gives can be about messages the app has, until it has confirmed them. Needs the `message` table.
    static func createTable(in conn: Database) throws {
        guard try !conn.tableExists("expiry") else { return }
        // One row of two times, kept until sign-out wipes it.
        try conn.execute(sql: """
            CREATE TABLE expiry(
                id INTEGER PRIMARY KEY CHECK (id = 1), told_at DOUBLE, latest_at DOUBLE, awaits_baseline INTEGER);
            INSERT INTO expiry(id, awaits_baseline)
                SELECT 1, EXISTS(SELECT 1 FROM message WHERE is_mine = 0);
            """)
    }
}

/// GRDB/SQLCipher-backed ``ExpiryStore``, over the table that ``GRDBMessageRepository`` creates.
struct GRDBExpiryStore: ExpiryStore {
    let database: DatabaseQueue

    func note(_ expiredAt: Date?, isBaseline: Bool) throws {
        let seconds = expiredAt?.timeIntervalSince1970
        try database.write { conn in
            if try Bool.fetchOne(conn, sql: "SELECT awaits_baseline FROM expiry") ?? false {
                guard isBaseline else { return }
                try conn.execute(sql: "UPDATE expiry SET told_at = ?, latest_at = ?, awaits_baseline = 0",
                                 arguments: [seconds, seconds])
            } else if let seconds {
                try conn.execute(sql: "UPDATE expiry SET latest_at = ?", arguments: [seconds])
            }
        }
    }

    func untold() throws -> Date? {
        try database.readUnlessClosed { conn in
            try Double.fetchOne(conn, sql: """
                SELECT latest_at FROM expiry WHERE latest_at IS NOT NULL AND (told_at IS NULL OR latest_at > told_at)
                """).map(Date.init(timeIntervalSince1970:))
        }
    }

    func markTold(_ expiredAt: Date) throws {
        try database.write { conn in
            try conn.execute(sql: "UPDATE expiry SET told_at = ?", arguments: [expiredAt.timeIntervalSince1970])
        }
    }
}
