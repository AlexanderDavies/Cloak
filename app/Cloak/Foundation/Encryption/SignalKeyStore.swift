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
    /// Also holds the messages, so that one can be saved in the transaction that decrypts it.
    let database: DatabaseQueue
    private let identity: IdentityKeyPair
    private let registrationId: UInt32
    private let keyChanges: KeyChangeLog
    private let sessionLock = NSLock()

    /// Runs one whole libsignal operation (load session → crypto → store session) exclusively.
    /// Each store call is individually serialised by `DatabaseQueue`, but the operation as a whole
    /// is not: concurrent encrypts/decrypts on one session (backlog sync, live receive, sending)
    /// would otherwise overwrite each other's ratchet state. Not reentrant — never nest.
    ///
    /// Lock order: this first, then the database queue.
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
    ///
    /// A new identity also drops the confirmations not yet answered: a sender may since have replaced a message with a
    /// copy for the new key under the same id, which a late confirmation would delete
    /// (docs/contracts/feature4-saved-messages.md).
    func saveLocalIdentity() throws {
        let serialized = identity.serialize()
        let regId = registrationId
        try database.write { connection in
            let stored = try Data.fetchOne(connection, sql: "SELECT keypair FROM local_identity WHERE id = 0")
            if stored != serialized { try ConfirmationRows.removeAll(in: connection) }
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

    // MARK: - On an open connection

    /// These stores on the caller's open connection, for work that must succeed or fail as a whole.
    func stores(on connection: Database) -> TransactionKeyStore {
        TransactionKeyStore(
            connection: connection, identity: identity, registrationId: registrationId, keyChanges: keyChanges)
    }

    private func reading<T>(_ operation: (TransactionKeyStore) throws -> T) throws -> T {
        try database.readUnlessClosed { try operation(stores(on: $0)) }
    }

    private func writing<T>(_ operation: (TransactionKeyStore) throws -> T) throws -> T {
        try database.write { try operation(stores(on: $0)) }
    }

    // MARK: - IdentityKeyStore

    func identityKeyPair(context: StoreContext) throws -> IdentityKeyPair { identity }

    func localRegistrationId(context: StoreContext) throws -> UInt32 { registrationId }

    func saveIdentity(
        _ identity: IdentityKey, for address: ProtocolAddress, context: StoreContext
    ) throws -> IdentityChange {
        try writing { try $0.saveIdentity(identity, for: address, context: context) }
    }

    func isTrustedIdentity(
        _ identity: IdentityKey, for address: ProtocolAddress, direction: Direction,
        context: StoreContext
    ) throws -> Bool {
        try reading { try $0.isTrustedIdentity(identity, for: address, direction: direction, context: context) }
    }

    func identity(for address: ProtocolAddress, context: StoreContext) throws -> IdentityKey? {
        try reading { try $0.identity(for: address, context: context) }
    }

    // MARK: - PreKeyStore

    func storePreKey(_ record: PreKeyRecord, id: UInt32, context: StoreContext) throws {
        try writing { try $0.storePreKey(record, id: id, context: context) }
    }

    func loadPreKey(id: UInt32, context: StoreContext) throws -> PreKeyRecord {
        try reading { try $0.loadPreKey(id: id, context: context) }
    }

    func removePreKey(id: UInt32, context: StoreContext) throws {
        try writing { try $0.removePreKey(id: id, context: context) }
    }

    // MARK: - SignedPreKeyStore

    func storeSignedPreKey(
        _ record: LibSignalClient.SignedPreKeyRecord, id: UInt32, context: StoreContext
    ) throws {
        try writing { try $0.storeSignedPreKey(record, id: id, context: context) }
    }

    func loadSignedPreKey(id: UInt32, context: StoreContext) throws -> LibSignalClient.SignedPreKeyRecord {
        try reading { try $0.loadSignedPreKey(id: id, context: context) }
    }

    // MARK: - SessionStore

    func storeSession(
        _ record: SessionRecord, for address: ProtocolAddress, context: StoreContext
    ) throws {
        try writing { try $0.storeSession(record, for: address, context: context) }
    }

    func loadSession(for address: ProtocolAddress, context: StoreContext) throws -> SessionRecord? {
        try reading { try $0.loadSession(for: address, context: context) }
    }

    func loadExistingSessions(
        for addresses: [ProtocolAddress], context: StoreContext
    ) throws -> [SessionRecord] {
        try reading { try $0.loadExistingSessions(for: addresses, context: context) }
    }

    // MARK: - KyberPreKeyStore (PQXDH last-resort key)

    func storeKyberPreKey(_ record: KyberPreKeyRecord, id: UInt32, context: StoreContext) throws {
        try writing { try $0.storeKyberPreKey(record, id: id, context: context) }
    }

    func loadKyberPreKey(id: UInt32, context: StoreContext) throws -> KyberPreKeyRecord {
        try reading { try $0.loadKyberPreKey(id: id, context: context) }
    }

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
            try writing { stores in
                _ = try stores.saveIdentity(identity, for: address, context: context)
                try stores.storeSession(session, for: address, context: context)
            }
        }
    }
}
