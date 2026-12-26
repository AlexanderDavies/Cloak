import Foundation
import GRDB
import LibSignalClient
import OSLog

/// Stores freshly generated device private key material into the encrypted store (app/CLAUDE.md encryption boundary).
///
/// This is the seam the registration orchestration depends on, so the private keys backing the
/// published public bundle survive across launches and can be served to libsignal later.
protocol DeviceKeyVault: Sendable {
    /// Persists the identity keypair, signed prekey, Kyber prekey and one-time prekeys into the
    /// encrypted store, and moves ``nextOneTimePreKeyId()`` past the one-time prekeys' ids.
    func persist(_ keys: GeneratedDeviceKeys) throws
    /// The stored identity, signed prekey and Kyber prekey, with no one-time prekeys; `nil` when no
    /// complete set was ever stored. Throws when the store cannot be read.
    func storedKeys() throws -> GeneratedDeviceKeys?
    /// The id for the next new one-time prekey: past every id persisted so far, so a published id is
    /// never handed out again, even after the device has used and deleted that prekey.
    func nextOneTimePreKeyId() throws -> UInt32
    /// Whether a local identity has already been persisted.
    func hasIdentity() -> Bool
}

/// GRDB/SQLCipher-backed ``DeviceKeyVault`` over the ``EncryptedDatabase`` queue.
struct GRDBDeviceKeyVault: DeviceKeyVault {
    private static let log = Log.logger(category: "encryption")

    private let database: DatabaseQueue

    init(database: DatabaseQueue) {
        self.database = database
    }

    func persist(_ keys: GeneratedDeviceKeys) throws {
        let store = try SignalKeyStore(
            database: database,
            identity: keys.identityKeyPair,
            registrationId: keys.registrationId)
        try store.saveLocalIdentity()

        for prekey in keys.oneTimePreKeys {
            let record = try LibSignalClient.PreKeyRecord(id: prekey.id, privateKey: prekey.keyPair)
            try store.storePreKey(record, id: prekey.id, context: NullContext())
        }

        let timestamp = UInt64(Date().timeIntervalSince1970 * 1000)
        let signedRecord = try LibSignalClient.SignedPreKeyRecord(
            id: keys.signedPreKey.id,
            timestamp: timestamp,
            privateKey: keys.signedPreKey.keyPair,
            signature: keys.signedPreKeySignature)
        try store.storeSignedPreKey(signedRecord, id: keys.signedPreKey.id, context: NullContext())

        // Persist the last-resort Kyber (PQXDH) prekey private material.
        let kyberRecord = try KyberPreKeyRecord(
            id: keys.kyberPreKeyId,
            timestamp: timestamp,
            keyPair: keys.kyberPreKey,
            signature: keys.kyberPreKeySignature)
        try store.storeKyberPreKey(kyberRecord, id: keys.kyberPreKeyId, context: NullContext())

        if let last = keys.oneTimePreKeys.last {
            let next = last.id % SignalKeyGenerator.maxOneTimePreKeyId + 1
            try database.write { conn in
                try Self.createCounter(conn)
                try conn.execute(
                    sql: "INSERT OR REPLACE INTO one_time_prekey_counter(id, next_id) VALUES (0, ?)",
                    arguments: [Int(next)])
            }
        }
    }

    func storedKeys() throws -> GeneratedDeviceKeys? {
        // A device that never stored keys has no key tables yet; any other read failure throws.
        guard try database.readUnlessClosed({ try $0.tableExists("local_identity") }),
              let (identity, registrationId) = try SignalKeyStore.loadLocalIdentity(database) else {
            return nil
        }
        // Signed and Kyber prekey ids are fixed at 1 today; the latest row is the current one.
        let rows = try database.readUnlessClosed { conn in
            (
                try Data.fetchOne(conn, sql: "SELECT record FROM signed_prekey ORDER BY id DESC LIMIT 1"),
                try Data.fetchOne(conn, sql: "SELECT record FROM kyber_prekey ORDER BY id DESC LIMIT 1")
            )
        }
        // An identity without its prekeys means persisting stopped part-way, and keys are always
        // persisted before they are published, so that identity never reached the server.
        guard let signedData = rows.0, let kyberData = rows.1 else { return nil }
        let signed = try LibSignalClient.SignedPreKeyRecord(bytes: signedData)
        let kyber = try KyberPreKeyRecord(bytes: kyberData)
        // An older build regenerated on retry and could stop after saving a new identity over the
        // earlier identity's prekeys. That bundle would not verify, and the identity was never
        // published (keys are persisted before publishing), so it is not reused.
        let identityKey = identity.identityKey.publicKey
        guard try identityKey.verifySignature(
                  message: signed.publicKey().serialize(), signature: signed.signature),
              try identityKey.verifySignature(
                  message: kyber.publicKey().serialize(), signature: kyber.signature) else {
            Self.log.notice("Stored prekeys do not match the stored identity; generating new keys")
            return nil
        }
        return GeneratedDeviceKeys(
            registrationId: registrationId,
            identityKeyPair: identity,
            signedPreKey: SignedPreKeyRecord(id: signed.id, keyPair: try signed.privateKey()),
            signedPreKeySignature: signed.signature,
            oneTimePreKeys: [],
            kyberPreKey: try kyber.keyPair(),
            kyberPreKeyId: kyber.id,
            kyberPreKeySignature: kyber.signature)
    }

    func nextOneTimePreKeyId() throws -> UInt32 {
        try database.write { conn in
            try Self.createCounter(conn)
            if let next = try Int.fetchOne(conn, sql: "SELECT next_id FROM one_time_prekey_counter WHERE id = 0") {
                return UInt32(next)
            }
            // No counter yet: a new device starts at 1. A device that stored keys before the counter
            // existed published ids 1...100 (prekeys it used are deleted), so it continues past both.
            guard try conn.tableExists("prekey") else { return 1 }
            let maxStored = try Int.fetchOne(conn, sql: "SELECT MAX(id) FROM prekey") ?? 0
            return UInt32(max(maxStored, Self.idsBeforeCounter) % Int(SignalKeyGenerator.maxOneTimePreKeyId) + 1)
        }
    }

    /// One-time prekey ids 1...100 were the only ones generated before the counter was added.
    private static let idsBeforeCounter = 100

    private static func createCounter(_ conn: Database) throws {
        try conn.execute(sql: """
            CREATE TABLE IF NOT EXISTS one_time_prekey_counter(
                id INTEGER PRIMARY KEY CHECK (id = 0),
                next_id INTEGER NOT NULL)
            """)
    }

    func hasIdentity() -> Bool {
        // An empty store and a failed load both resolve to `false`; the failure is logged.
        do {
            return try SignalKeyStore.loadLocalIdentity(database) != nil
        } catch {
            Self.log.error("Identity load failed \(Log.kind(of: error), privacy: .public)")
            return false
        }
    }
}
