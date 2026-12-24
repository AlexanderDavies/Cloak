import Foundation
import GRDB
import LibSignalClient
@testable import Cloak

enum ForgedSignature: CaseIterable { case signedPreKey, kyberPreKey }

/// One installation of Cloak: its own keys and encrypted store.
struct Install {
    /// Everything a refused key must leave as it was.
    struct TrustState: Equatable {
        let key: Data?
        let session: Data?
        let changes: [KeyChange]
    }

    let database: DatabaseQueue
    let store: SignalKeyStore
    let establisher: SessionEstablisher
    let crypto: MessageCrypto
    private let keys: GeneratedDeviceKeys

    init(_ sub: String, now: Date = Date(timeIntervalSince1970: 0)) throws {
        database = try Self.openDatabase()
        keys = try SignalKeyGenerator.generate(oneTimeCount: 2)
        try GRDBDeviceKeyVault(database: database).persist(keys)
        store = try SignalKeyStore(
            database: database, identity: keys.identityKeyPair, registrationId: keys.registrationId, now: { now })
        let address = try ProtocolAddress(name: sub, deviceId: 1)
        establisher = SessionEstablisher(store: store, localAddress: address)
        crypto = MessageCrypto(store: store, localAddress: address)
    }

    static func openDatabase() throws -> DatabaseQueue {
        try EncryptedDatabase.open(path: NSTemporaryDirectory() + "kc-\(UUID().uuidString).sqlite", passphrase: "k")
    }

    var identityKey: Data { keys.identityKeyPair.identityKey.serialize() }

    /// What the server hands out. Each new session takes its own one-time prekey, by index; there is none past the
    /// last.
    func bundle(oneTimePreKey index: Int = 0, forging forged: ForgedSignature? = nil) -> RemotePreKeyBundle {
        func signature(_ signature: Data, forgedIf isForged: Bool) -> String {
            var bytes = signature
            if isForged { bytes[bytes.startIndex] ^= 0xFF }
            return bytes.base64EncodedString()
        }
        let oneTime = keys.oneTimePreKeys.dropFirst(index).first
        return RemotePreKeyBundle(
            registrationId: keys.registrationId,
            deviceId: 1,
            identityKey: identityKey.base64EncodedString(),
            signedPreKey: .init(
                keyId: keys.signedPreKey.id,
                publicKey: keys.signedPreKey.keyPair.publicKey.serialize().base64EncodedString(),
                signature: signature(keys.signedPreKeySignature, forgedIf: forged == .signedPreKey)),
            oneTimePreKey: oneTime.map {
                .init(keyId: $0.id, publicKey: $0.keyPair.publicKey.serialize().base64EncodedString())
            },
            kyberPreKey: .init(
                keyId: keys.kyberPreKeyId,
                publicKey: keys.kyberPreKey.publicKey.serialize().base64EncodedString(),
                signature: signature(keys.kyberPreKeySignature, forgedIf: forged == .kyberPreKey)))
    }

    func encrypt(_ text: String, to sub: String) throws -> EncryptedPayload {
        try crypto.encrypt(Data(text.utf8), to: sub, deviceId: 1)
    }

    func decrypt(_ payload: EncryptedPayload, from sub: String) throws -> String? {
        let plaintext = try crypto.decrypt(payload.ciphertext, type: payload.type, from: sub, deviceId: 1)
        return String(bytes: plaintext, encoding: .utf8)
    }

    func storedKey(of sub: String) throws -> Data? {
        try store.identity(for: ProtocolAddress(name: sub, deviceId: 1), context: NullContext())?.serialize()
    }

    /// Stores a key that belongs to nobody, as a message whose key was swapped on the way does.
    func storeStrayKey(for sub: String) throws {
        _ = try store.saveIdentity(
            IdentityKeyPair.generate().identityKey, for: ProtocolAddress(name: sub, deviceId: 1),
            context: NullContext())
    }

    func forgetSessions() throws {
        try database.write { try $0.execute(sql: "DELETE FROM session") }
    }

    func trustState(of sub: String) throws -> TrustState {
        TrustState(
            key: try storedKey(of: sub),
            session: try store.loadSession(for: ProtocolAddress(name: sub, deviceId: 1), context: NullContext())?
                .serialize(),
            changes: try store.changes(peerSub: sub))
    }
}

extension Install {
    /// Alice and Bob after a message each way, so both hold an acknowledged session.
    /// - Parameter now: the time Alice notices key changes at.
    static func chattingPair(now: Date = Date(timeIntervalSince1970: 0)) throws -> (alice: Install, bob: Install) {
        let alice = try Install("alice", now: now)
        let bob = try Install("bob")
        try alice.establisher.establishOutbound(with: bob.bundle(), recipientSub: "bob")
        _ = try bob.decrypt(try alice.encrypt("hello", to: "bob"), from: "alice")
        _ = try alice.decrypt(try bob.encrypt("hi", to: "alice"), from: "bob")
        return (alice, bob)
    }
}
