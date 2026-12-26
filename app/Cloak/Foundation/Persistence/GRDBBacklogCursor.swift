import Foundation
import GRDB
import OSLog

protocol BacklogCursorStore: Sendable {
    func highWaterMark() -> String?
    func advance(to cursor: String)
    /// Whether it is settled that the user knows, or need not know, about messages from before a reinstall or a
    /// sign-out.
    func isToldAboutEarlierMessages() -> Bool
    func markToldAboutEarlierMessages()
}

/// Single-row store of the last successfully-consumed backlog cursor, and of whether the user was told about messages
/// from before a reinstall or a sign-out.
///
/// `BacklogSync` advances the mark only past messages it has decrypted and persisted, never ahead of
/// them: Double-Ratchet decryption is destructive, so skipping an unconsumed message loses it forever,
/// while losing the mark itself just costs a harmless re-pull (the message repository dedupes on
/// `message_id`). That asymmetry is why a read failure resolves to `nil` rather than throwing or
/// guessing — fail-safe toward re-pulling, never toward skipping.
struct GRDBBacklogCursor: BacklogCursorStore {
    private static let log = Log.logger(category: "persistence")

    private let database: DatabaseQueue

    init(database: DatabaseQueue) throws {
        self.database = database
        try database.write { conn in
            try conn.execute(sql: """
                CREATE TABLE IF NOT EXISTS backlog_cursor(
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    cursor TEXT NOT NULL
                )
                """)
            try Self.createToldTable(conn)
        }
    }

    /// A row means told. An install that has a cursor when the table is created is an updated one, not a new one, so it
    /// counts as told. Decided only then: a first sync that stops part-way leaves a cursor too.
    private static func createToldTable(_ conn: Database) throws {
        guard try !conn.tableExists("earlier_messages_told") else { return }
        // Kept until sign-out wipes it.
        try conn.execute(sql: """
            CREATE TABLE earlier_messages_told(id INTEGER PRIMARY KEY CHECK (id = 1));
            INSERT INTO earlier_messages_told(id) SELECT 1 FROM backlog_cursor;
            """)
    }

    func highWaterMark() -> String? {
        do {
            return try database.readUnlessClosed { conn in
                try String.fetchOne(conn, sql: "SELECT cursor FROM backlog_cursor WHERE id = 1")
            }
        } catch {
            Self.log.error("Backlog cursor read failed \(Log.kind(of: error), privacy: .public)")
            return nil
        }
    }

    /// A failed write is logged and leaves the mark where it was: the next sync re-pulls, and
    /// `BacklogSync` stops paging when the mark does not move.
    func advance(to cursor: String) {
        do {
            try database.write { conn in
                try conn.execute(sql: """
                    INSERT INTO backlog_cursor(id, cursor) VALUES (1, ?)
                    ON CONFLICT(id) DO UPDATE SET cursor = excluded.cursor
                    """, arguments: [cursor])
            }
        } catch {
            Self.log.error("Backlog cursor write failed \(Log.kind(of: error), privacy: .public)")
        }
    }

    /// A failed read counts as told: saying nothing is better than saying it at every launch.
    func isToldAboutEarlierMessages() -> Bool {
        do {
            return try database.readUnlessClosed { conn in
                try Bool.fetchOne(conn, sql: "SELECT EXISTS(SELECT 1 FROM earlier_messages_told)") ?? false
            }
        } catch {
            Self.log.error("Earlier messages flag read failed \(Log.kind(of: error), privacy: .public)")
            return true
        }
    }

    /// A failed write is logged; the user is then told again after the next sync.
    func markToldAboutEarlierMessages() {
        do {
            try database.write { try $0.execute(sql: "INSERT OR IGNORE INTO earlier_messages_told(id) VALUES (1)") }
        } catch {
            Self.log.error("Earlier messages flag write failed \(Log.kind(of: error), privacy: .public)")
        }
    }
}
