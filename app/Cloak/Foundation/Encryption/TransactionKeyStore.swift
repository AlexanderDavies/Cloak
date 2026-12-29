import Foundation
import GRDB
import LibSignalClient

/// The libsignal stores on one open connection, so that what libsignal reads and writes belongs to the caller's
/// transaction: when that is rolled back, so is every change to the keys and sessions. It holds all the SQL;
/// ``SignalKeyStore`` runs each call in a transaction of its own.
///
/// Valid only inside the database access that gave the connection.
final class TransactionKeyStore: IdentityKeyStore, PreKeyStore, SignedPreKeyStore, SessionStore, KyberPreKeyStore {
    private let connection: Database
    private let identity: IdentityKeyPair
    private let registrationId: UInt32
    private let keyChanges: KeyChangeLog

    init(connection: Database, identity: IdentityKeyPair, registrationId: UInt32, keyChanges: KeyChangeLog) {
        self.connection = connection
        self.identity = identity
        self.registrationId = registrationId
        self.keyChanges = keyChanges
    }

    // MARK: - IdentityKeyStore

    func identityKeyPair(context: StoreContext) throws -> IdentityKeyPair { identity }

    func localRegistrationId(context: StoreContext) throws -> UInt32 { registrationId }

    /// Stores the contact's key and records a change when it is new for them.
    func saveIdentity(
        _ identity: IdentityKey, for address: ProtocolAddress, context: StoreContext
    ) throws -> IdentityChange {
        let serialized = identity.serialize()
        let existing = try storedIdentity(of: address)
        let replacesStoredKey = existing != nil && existing != serialized
        try connection.execute(
            sql: "INSERT OR REPLACE INTO peer_identity(name, key) VALUES (?, ?)",
            arguments: [address.name, serialized])
        try keyChanges.record(
            serialized, for: address.name, replacesStoredKey: replacesStoredKey, in: connection)
        return replacesStoredKey ? .replacedExisting : .newOrUnchanged
    }

    func isTrustedIdentity(
        _ identity: IdentityKey, for address: ProtocolAddress, direction: Direction, context: StoreContext
    ) throws -> Bool {
        // A contact who reinstalls, or signs out and in again, writes with a new key, and libsignal saves it only once
        // the message has decrypted.
        if direction == .receiving { return true }
        // Sending, which includes starting a session from a bundle, trusts a first key and then only the stored one.
        // A changed key is accepted for sending only through `SignalKeyStore.replaceSession`.
        guard let stored = try self.identity(for: address, context: context) else { return true }
        return stored == identity
    }

    func identity(for address: ProtocolAddress, context: StoreContext) throws -> IdentityKey? {
        try storedIdentity(of: address).map { try IdentityKey(bytes: $0) }
    }

    private func storedIdentity(of address: ProtocolAddress) throws -> Data? {
        try Data.fetchOne(
            connection, sql: "SELECT key FROM peer_identity WHERE name = ?", arguments: [address.name])
    }

    // MARK: - PreKeyStore

    func storePreKey(_ record: PreKeyRecord, id: UInt32, context: StoreContext) throws {
        try connection.execute(
            sql: "INSERT OR REPLACE INTO prekey(id, record) VALUES (?, ?)", arguments: [Int(id), record.serialize()])
    }

    func loadPreKey(id: UInt32, context: StoreContext) throws -> PreKeyRecord {
        guard let data = try Data.fetchOne(
            connection, sql: "SELECT record FROM prekey WHERE id = ?", arguments: [Int(id)])
        else { throw SignalError.invalidKeyIdentifier("no prekey \(id)") }
        return try PreKeyRecord(bytes: data)
    }

    func removePreKey(id: UInt32, context: StoreContext) throws {
        try connection.execute(sql: "DELETE FROM prekey WHERE id = ?", arguments: [Int(id)])
    }

    // MARK: - SignedPreKeyStore

    // Fully qualified: the app defines its own value-type `SignedPreKeyRecord`, which would otherwise shadow
    // libsignal's record type inside this module.
    func storeSignedPreKey(
        _ record: LibSignalClient.SignedPreKeyRecord, id: UInt32, context: StoreContext
    ) throws {
        try connection.execute(
            sql: "INSERT OR REPLACE INTO signed_prekey(id, record) VALUES (?, ?)",
            arguments: [Int(id), record.serialize()])
    }

    func loadSignedPreKey(id: UInt32, context: StoreContext) throws -> LibSignalClient.SignedPreKeyRecord {
        guard let data = try Data.fetchOne(
            connection, sql: "SELECT record FROM signed_prekey WHERE id = ?", arguments: [Int(id)])
        else { throw SignalError.invalidKeyIdentifier("no signed prekey \(id)") }
        return try LibSignalClient.SignedPreKeyRecord(bytes: data)
    }

    // MARK: - SessionStore

    /// Composite key for a `ProtocolAddress`: `"<name>.<deviceId>"`.
    private func sessionKey(_ address: ProtocolAddress) -> String {
        "\(address.name).\(address.deviceId)"
    }

    func storeSession(_ record: SessionRecord, for address: ProtocolAddress, context: StoreContext) throws {
        try connection.execute(
            sql: "INSERT OR REPLACE INTO session(address, record) VALUES (?, ?)",
            arguments: [sessionKey(address), record.serialize()])
    }

    func loadSession(for address: ProtocolAddress, context: StoreContext) throws -> SessionRecord? {
        try Data.fetchOne(
            connection, sql: "SELECT record FROM session WHERE address = ?", arguments: [sessionKey(address)]
        ).map { try SessionRecord(bytes: $0) }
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
        try connection.execute(
            sql: "INSERT OR REPLACE INTO kyber_prekey(id, record) VALUES (?, ?)",
            arguments: [Int(id), record.serialize()])
    }

    func loadKyberPreKey(id: UInt32, context: StoreContext) throws -> KyberPreKeyRecord {
        guard let data = try Data.fetchOne(
            connection, sql: "SELECT record FROM kyber_prekey WHERE id = ?", arguments: [Int(id)])
        else { throw SignalError.invalidKeyIdentifier("no kyber prekey \(id)") }
        return try KyberPreKeyRecord(bytes: data)
    }

    /// Last-resort Kyber prekeys are reusable — this is intentionally a no-op.
    func markKyberPreKeyUsed(
        id: UInt32, signedPreKeyId: UInt32, baseKey: PublicKey, context: StoreContext
    ) throws {
        // No-op: the last-resort key is never consumed; it stays in the store indefinitely.
    }
}
