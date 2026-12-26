import Foundation
import GRDB

/// Which account's messages and keys this iPhone holds, by token `sub`.
protocol DeviceOwnerStore: Sendable {
    /// `nil` only when no owner is recorded; a failed read throws.
    func owner() throws -> String?
    /// Records the owner. Throws if a different one is already recorded.
    func setOwner(_ sub: String) throws
}

enum DeviceOwnerError: Error { case anotherOwner }

/// GRDB/SQLCipher-backed ``DeviceOwnerStore``: a single-row table in the encrypted ``EncryptedDatabase``, so the
/// record lives and dies with the data it describes.
struct GRDBDeviceOwnerStore: DeviceOwnerStore {
    private let database: DatabaseQueue

    init(database: DatabaseQueue) throws {
        self.database = database
        try database.write { conn in
            try conn.execute(sql: """
                CREATE TABLE IF NOT EXISTS device_owner(
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    sub TEXT NOT NULL
                )
                """)
        }
    }

    func owner() throws -> String? {
        try database.readUnlessClosed(Self.fetchOwner)
    }

    func setOwner(_ sub: String) throws {
        try database.write { conn in
            try conn.execute(sql: "INSERT INTO device_owner(id, sub) VALUES (1, ?) ON CONFLICT(id) DO NOTHING",
                             arguments: [sub])
            guard try Self.fetchOwner(conn) == sub else { throw DeviceOwnerError.anotherOwner }
        }
    }

    private static func fetchOwner(_ conn: Database) throws -> String? {
        try String.fetchOne(conn, sql: "SELECT sub FROM device_owner WHERE id = 1")
    }
}
