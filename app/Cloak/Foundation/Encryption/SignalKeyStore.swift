import Foundation
import GRDB
import LibSignalClient

/// GRDB-backed libsignal stores for identity, prekeys, and sessions (app/CLAUDE.md encryption boundary).
///
/// Persists key material into the SQLCipher-encrypted database opened by ``EncryptedDatabase``.
/// `SenderKeyStore` is deferred. All record blobs are stored via `record.serialize()` and
/// rehydrated with the matching `init(bytes:)` deserializer.
///
/// The libsignal store protocols are synchronous (`throws`) and take a `StoreContext`; this type
/// conforms to the exact installed signatures, including `saveIdentity` returning `IdentityChange`.
///
/// `@unchecked Sendable`: `DatabaseQueue` owns its own serial queue; `IdentityKeyPair`/`UInt32` are
/// value types. Swift cannot verify this automatically because the class is not an `actor`.
final class SignalKeyStore: IdentityKeyStore, PreKeyStore, SignedPreKeyStore, SessionStore,
    KyberPreKeyStore, @unchecked Sendable {
    private let database: DatabaseQueue
    private let identity: IdentityKeyPair
    private let registrationId: UInt32
    private let keyChanges: KeyChangeLog
    private let sessionLock = NSLock()

    /// Runs one whole libsignal operation (load session → crypto → store session) exclusively.
    /// Each store call is individually serialised by `DatabaseQueue`, but the operation as a whole
    /// is not: concurrent encrypts/decrypts on one session (backlog sync, live receive, sending)
    /// would otherwise overwrite each other's ratchet state. Not reentrant — never nest.
    func exclusively<T>(_ operation: () throws -> T) rethrows -> T {
        try sessionLock.withLock(operation)
    }

    /// - Parameters:
    ///   - database: The encrypted GRDB queue (from ``EncryptedDatabase``) holding key material.
    ///   - identity: This device's long-term identity key pair.
    ///   - registrationId: This device's libsignal registration id.
    ///   - now: The time a key change is noticed at.
    init(
        database: DatabaseQueue, identity: IdentityKeyPair, registrationId: UInt32,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.database = database
        self.identity = identity
        self.registrationId = registrationId
        self.keyChanges = KeyChangeLog(now: now)
        try database.write { connection in
            try connection.execute(
                sql: "CREATE TABLE IF NOT EXISTS prekey(id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
            try connection.execute(
                sql: """
                    CREATE TABLE IF NOT EXISTS signed_prekey(id INTEGER PRIMARY KEY, record BLOB NOT NULL)
                    """)
            try connection.execute(
                sql: "CREATE TABLE IF NOT EXISTS peer_identity(name TEXT PRIMARY KEY, key BLOB NOT NULL)")
            // Single-row table: this device's long-term identity keypair + registration id.
            try connection.execute(
                sql: """
                    CREATE TABLE IF NOT EXISTS local_identity(
                        id INTEGER PRIMARY KEY CHECK (id = 0),
                        keypair BLOB NOT NULL,
                        registration_id INTEGER NOT NULL)
                    """)
            // Double-Ratchet session state keyed by "<name>.<deviceId>".
            try connection.execute(
                sql: """
                    CREATE TABLE IF NOT EXISTS session(
                        address TEXT PRIMARY KEY,
                        record BLOB NOT NULL)
                    """)
            // Last-resort ML-KEM-1024 (Kyber) prekey for PQXDH.
            try connection.execute(
                sql: """
                    CREATE TABLE IF NOT EXISTS kyber_prekey(
                        id INTEGER PRIMARY KEY,
                        record BLOB NOT NULL)
                    """)
            try keyChanges.prepare(connection)
        }
    }

    // MARK: - Local identity persistence

    /// Persists this device's in-memory identity keypair + registration id into the encrypted store
    /// so a later launch can rebuild the store from disk via ``loadLocalIdentity(_:)``.
    func saveLocalIdentity() throws {
        let serialized = identity.serialize()
        let regId = registrationId
        try database.write { connection in
            try connection.execute(
                sql: """
                    INSERT OR REPLACE INTO local_identity(id, keypair, registration_id)
                    VALUES (0, ?, ?)
                    """,
                arguments: [serialized, Int(regId)])
        }
    }

    /// Reloads the persisted local identity keypair + registration id, or `nil` if none was saved.
    static func loadLocalIdentity(_ database: DatabaseQueue) throws -> (IdentityKeyPair, UInt32)? {
        let row = try database.readUnlessClosed { connection in
            try Row.fetchOne(
                connection, sql: "SELECT keypair, registration_id FROM local_identity WHERE id = 0")
        }
        guard let row else { return nil }
        let keypair = try IdentityKeyPair(bytes: row["keypair"] as Data)
        let regId = UInt32(row["registration_id"] as Int)
        return (keypair, regId)
    }

    // MARK: - IdentityKeyStore

    func identityKeyPair(context: StoreContext) throws -> IdentityKeyPair { identity }

    func localRegistrationId(context: StoreContext) throws -> UInt32 { registrationId }

    func saveIdentity(
        _ identity: IdentityKey, for address: ProtocolAddress, context: StoreContext
    ) throws -> IdentityChange {
        try database.write { try saveIdentity(identity, for: address, in: $0) }
    }

    /// Stores the contact's key and, in the same transaction, records a change when it is new for them.
    private func saveIdentity(
        _ identity: IdentityKey, for address: ProtocolAddress, in connection: Database
    ) throws -> IdentityChange {
        let serialized = identity.serialize()
        let existing = try Data.fetchOne(
            connection, sql: "SELECT key FROM peer_identity WHERE name = ?", arguments: [address.name])
        let replacesStoredKey = existing != nil && existing != serialized
        try connection.execute(
            sql: "INSERT OR REPLACE INTO peer_identity(name, key) VALUES (?, ?)",
            arguments: [address.name, serialized])
        try keyChanges.record(
            serialized, for: address.name, replacesStoredKey: replacesStoredKey, in: connection)
        return replacesStoredKey ? .replacedExisting : .newOrUnchanged
    }

    func isTrustedIdentity(
        _ identity: IdentityKey, for address: ProtocolAddress, direction: Direction,
        context: StoreContext
    ) throws -> Bool {
        // A contact who reinstalls, or signs out and in again, writes with a new key, and libsignal saves it only once
        // the message has decrypted.
        if direction == .receiving { return true }
        // Sending, which includes starting a session from a bundle, trusts a first key and then only the stored one.
        // A changed key is accepted for sending only through `replaceSession`.
        guard let stored = try self.identity(for: address, context: context) else { return true }
        return stored == identity
    }

    func identity(for address: ProtocolAddress, context: StoreContext) throws -> IdentityKey? {
        let data = try database.readUnlessClosed {
            try Data.fetchOne(
                $0, sql: "SELECT key FROM peer_identity WHERE name = ?", arguments: [address.name])
        }
        return try data.map { try IdentityKey(bytes: $0) }
    }

    // MARK: - PreKeyStore

    func storePreKey(_ record: PreKeyRecord, id: UInt32, context: StoreContext) throws {
        try database.write {
            try $0.execute(
                sql: "INSERT OR REPLACE INTO prekey(id, record) VALUES (?, ?)",
                arguments: [Int(id), record.serialize()])
        }
    }

    func loadPreKey(id: UInt32, context: StoreContext) throws -> PreKeyRecord {
        guard
            let data = try database.readUnlessClosed({
                try Data.fetchOne(
                    $0, sql: "SELECT record FROM prekey WHERE id = ?", arguments: [Int(id)])
            })
        else { throw SignalError.invalidKeyIdentifier("no prekey \(id)") }
        return try PreKeyRecord(bytes: data)
    }

    func removePreKey(id: UInt32, context: StoreContext) throws {
        try database.write {
            try $0.execute(sql: "DELETE FROM prekey WHERE id = ?", arguments: [Int(id)])
        }
    }

    // MARK: - SignedPreKeyStore

    // Fully qualified: the app defines its own value-type `SignedPreKeyRecord` (Task E3), which
    // would otherwise shadow libsignal's record type inside this module.
    func storeSignedPreKey(
        _ record: LibSignalClient.SignedPreKeyRecord, id: UInt32, context: StoreContext
    ) throws {
        try database.write {
            try $0.execute(
                sql: "INSERT OR REPLACE INTO signed_prekey(id, record) VALUES (?, ?)",
                arguments: [Int(id), record.serialize()])
        }
    }

    func loadSignedPreKey(id: UInt32, context: StoreContext) throws
        -> LibSignalClient.SignedPreKeyRecord {
        guard
            let data = try database.readUnlessClosed({
                try Data.fetchOne(
                    $0, sql: "SELECT record FROM signed_prekey WHERE id = ?", arguments: [Int(id)])
            })
        else { throw SignalError.invalidKeyIdentifier("no signed prekey \(id)") }
        return try LibSignalClient.SignedPreKeyRecord(bytes: data)
    }

    // MARK: - SessionStore

    /// Composite key for a `ProtocolAddress`: `"<name>.<deviceId>"`.
    private func sessionKey(_ address: ProtocolAddress) -> String {
        "\(address.name).\(address.deviceId)"
    }

    func storeSession(
        _ record: SessionRecord, for address: ProtocolAddress, context: StoreContext
    ) throws {
        try database.write { try saveSession(record, for: address, in: $0) }
    }

    private func saveSession(
        _ record: SessionRecord, for address: ProtocolAddress, in connection: Database
    ) throws {
        try connection.execute(
            sql: "INSERT OR REPLACE INTO session(address, record) VALUES (?, ?)",
            arguments: [sessionKey(address), record.serialize()])
    }

    func loadSession(for address: ProtocolAddress, context: StoreContext) throws -> SessionRecord? {
        let data = try database.readUnlessClosed {
            try Data.fetchOne(
                $0, sql: "SELECT record FROM session WHERE address = ?",
                arguments: [sessionKey(address)])
        }
        return try data.map { try SessionRecord(bytes: $0) }
    }

    func loadExistingSessions(
        for addresses: [ProtocolAddress], context: StoreContext
    ) throws -> [SessionRecord] {
        try addresses.map { address in
            guard let session = try loadSession(for: address, context: context) else {
                throw SignalError.sessionNotFound(sessionKey(address))
            }
            return session
        }
    }

    // MARK: - KyberPreKeyStore (PQXDH last-resort key)

    func storeKyberPreKey(_ record: KyberPreKeyRecord, id: UInt32, context: StoreContext) throws {
        try database.write {
            try $0.execute(
                sql: "INSERT OR REPLACE INTO kyber_prekey(id, record) VALUES (?, ?)",
                arguments: [Int(id), record.serialize()])
        }
    }

    func loadKyberPreKey(id: UInt32, context: StoreContext) throws -> KyberPreKeyRecord {
        guard let data = try database.readUnlessClosed({
            try Data.fetchOne(
                $0, sql: "SELECT record FROM kyber_prekey WHERE id = ?", arguments: [Int(id)])
        }) else { throw SignalError.invalidKeyIdentifier("no kyber prekey \(id)") }
        return try KyberPreKeyRecord(bytes: data)
    }

    /// Last-resort Kyber prekeys are reusable — this is intentionally a no-op.
    func markKyberPreKeyUsed(
        id: UInt32, signedPreKeyId: UInt32, baseKey: PublicKey, context: StoreContext
    ) throws {
        // No-op: the last-resort key is never consumed; it stays in the store indefinitely.
    }
}

extension SignalKeyStore: KeyChangeReading {
    func changes(peerSub: String) throws -> [KeyChange] {
        try database.readUnlessClosed { try keyChanges.changes(peerSub: peerSub, in: $0) }
    }
}

extension SignalKeyStore {
    /// Replaces the session with `address`, accepting `identity` in place of the stored key. Exclusive, like every
    /// other libsignal operation.
    ///
    /// `establish` works on an in-memory store that trusts only `identity` and starts from the stored session record,
    /// so libsignal archives the old session and late messages on it still open. The key, the session and the change
    /// are then saved in one transaction; when `establish` throws, nothing is saved.
    func replaceSession(
        with address: ProtocolAddress, accepting identity: IdentityKey,
        establish: (InMemorySignalProtocolStore) throws -> Void
    ) throws {
        try exclusively {
            let context = NullContext()
            let staging = InMemorySignalProtocolStore(identity: self.identity, registrationId: registrationId)
            _ = try staging.saveIdentity(identity, for: address, context: context)
            if let current = try loadSession(for: address, context: context) {
                try staging.storeSession(current, for: address, context: context)
            }
            try establish(staging)
            guard let session = try staging.loadSession(for: address, context: context) else {
                throw SignalError.sessionNotFound("no session was established")
            }
            try database.write { connection in
                _ = try saveIdentity(identity, for: address, in: connection)
                try saveSession(session, for: address, in: connection)
            }
        }
    }
}
