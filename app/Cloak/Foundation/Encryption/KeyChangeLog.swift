import Foundation
import GRDB

/// A contact's identity key was replaced by one not seen before for them.
struct KeyChange: Equatable, Sendable {
    let id: String
    let peerSub: String
    let noticedAt: Date
}

/// Reads the key changes recorded for a contact.
protocol KeyChangeReading: Sendable {
    /// Every change recorded for `peerSub`, oldest first.
    func changes(peerSub: String) throws -> [KeyChange]
}

/// Every identity key seen for each contact, and the changes noticed. Its calls take the caller's connection, so
/// ``SignalKeyStore`` records a change in the transaction that replaces the key.
///
/// Seen keys are kept because an old message arriving late brings the earlier key back for a while: without them, one
/// change would be recorded again each time.
struct KeyChangeLog: Sendable {
    let now: @Sendable () -> Date

    /// Creates the tables and counts every key already stored in `peer_identity` as seen, so an install from before
    /// these tables existed records no change for the keys it has.
    func prepare(_ connection: Database) throws {
        // Kept until sign-out wipes it (roadmap H5).
        try connection.execute(sql: """
            CREATE TABLE IF NOT EXISTS seen_peer_identity(
                name TEXT NOT NULL,
                key  BLOB NOT NULL,
                PRIMARY KEY (name, key))
            """)
        // Kept until sign-out wipes it (roadmap H5).
        try connection.execute(sql: """
            CREATE TABLE IF NOT EXISTS key_change(
                id         TEXT   PRIMARY KEY,
                peer_sub   TEXT   NOT NULL,
                noticed_at DOUBLE NOT NULL)
            """)
        try connection.execute(
            sql: "CREATE INDEX IF NOT EXISTS idx_key_change_peer ON key_change(peer_sub, noticed_at)")
        try connection.execute(
            sql: "INSERT OR IGNORE INTO seen_peer_identity(name, key) SELECT name, key FROM peer_identity")
    }

    /// Marks `key` as seen for `peerSub`, and records a change when it replaces a stored key and is new for them.
    func record(_ key: Data, for peerSub: String, replacesStoredKey: Bool, in connection: Database) throws {
        try connection.execute(
            sql: "INSERT OR IGNORE INTO seen_peer_identity(name, key) VALUES (?, ?)", arguments: [peerSub, key])
        let isNew = connection.changesCount > 0
        guard isNew, replacesStoredKey else { return }
        try connection.execute(
            sql: "INSERT INTO key_change(id, peer_sub, noticed_at) VALUES (?, ?, ?)",
            arguments: [UUID().uuidString.lowercased(), peerSub, now().timeIntervalSince1970])
    }

    func changes(peerSub: String, in connection: Database) throws -> [KeyChange] {
        try Row.fetchAll(
            connection, sql: "SELECT * FROM key_change WHERE peer_sub = ? ORDER BY noticed_at, rowid",
            arguments: [peerSub]
        ).map { row in
            KeyChange(
                id: row["id"], peerSub: row["peer_sub"], noticedAt: Date(timeIntervalSince1970: row["noticed_at"]))
        }
    }
}
