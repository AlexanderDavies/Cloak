import Foundation
import GRDB
import LibSignalClient

/// The ciphertext produced by ``MessageCrypto/encrypt(_:to:deviceId:)`` together with its
/// Signal message type. The type determines which decrypt path the recipient must take.
struct EncryptedPayload: Sendable {
    let ciphertext: Data
    let type: SignalMessageType
    /// The recipient's public identity key this message can be opened with (33 bytes).
    let recipientIdentityKey: Data
}

/// Encrypts and decrypts Signal messages for a single local device (app/CLAUDE.md encryption boundary).
///
/// The first outbound message to a new peer is a `PreKeySignalMessage` (type == `.preKey`);
/// subsequent messages use the normal Double-Ratchet path (type == `.normal`). Recipients branch
/// on the envelope's `messageType` field (from ``SignalMessageType``) to choose the decrypt path.
///
/// - Important: A PQXDH session must be established in `store` (via ``SessionEstablisher``)
///   before `encrypt` is called. Opening a `.preKey` message establishes the
///   inbound session on the recipient's side as a side-effect.
protocol MessageCrypting: Sendable {
    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload
    /// Decrypts a message and hands its plaintext to `saving`, all in one transaction: when any step throws, nothing
    /// has changed and the same ciphertext still opens.
    func open<T>(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32,
                 saving: (Data, Database) throws -> T) throws -> T
}

/// Real ``MessageCrypting`` implementation backed by a ``SignalKeyStore``.
struct MessageCrypto: MessageCrypting {
    /// The Signal key store for this device — used as identity, session, prekey, and Kyber store.
    let store: SignalKeyStore
    /// This device's libsignal address: `ProtocolAddress(name: mySub, deviceId: 1)`.
    let localAddress: ProtocolAddress

    // MARK: - Encrypt

    /// Encrypts `plaintext` for the peer at `recipientSub`/`deviceId`.
    ///
    /// The first call to a new peer returns an ``EncryptedPayload`` with `type == .preKey`
    /// (a `PreKeySignalMessage`). Later calls return `type == .normal` (a `SignalMessage`).
    ///
    /// Throws ``IdentityKeyMismatchError`` when the peer's stored identity key is not the one the session uses.
    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        let peerAddress = try ProtocolAddress(name: recipientSub, deviceId: deviceId)
        let (encrypted, recipientKey) = try store.exclusively {
            let message = try IdentityKeyMismatchError.mapping {
                try signalEncrypt(
                    message: plaintext,
                    for: peerAddress,
                    localAddress: localAddress,
                    sessionStore: store,
                    identityStore: store,
                    context: NullContext())
            }
            // libsignal encrypts only when the session's key is the stored one, or saves it when none is stored, so
            // until another operation runs the stored key is the one this message was made for.
            return (message, try store.identity(for: peerAddress, context: NullContext()))
        }
        guard let recipientKey else { throw MessageCryptoError.recipientKeyMissing }
        // CiphertextMessage.MessageType is a struct (not an enum); compare against the static .preKey.
        let msgType: SignalMessageType = encrypted.messageType == .preKey ? .preKey : .normal
        return EncryptedPayload(
            ciphertext: encrypted.serialize(), type: msgType, recipientIdentityKey: recipientKey.serialize())
    }

    // MARK: - Decrypt

    func open<T>(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32,
                 saving: (Data, Database) throws -> T) throws -> T {
        try store.exclusively {
            try store.database.write { connection in
                let plaintext = try decrypt(
                    ciphertext, type: type, from: senderSub, deviceId: deviceId, in: connection)
                return try saving(plaintext, connection)
            }
        }
    }

    /// Decrypts a Signal ciphertext received from `senderSub`/`deviceId` as part of the caller's transaction, which
    /// must run inside ``SignalKeyStore/exclusively(_:)`` and also save the plaintext: decrypting spends the message's
    /// key.
    ///
    /// - Parameters:
    ///   - ciphertext: Raw ciphertext bytes (the `ciphertext` field of an ``EncryptedPayload``).
    ///   - type: The message type from the wire envelope; selects the decrypt path.
    ///   - senderSub: The sender's user sub (matches the `ProtocolAddress` name).
    ///   - deviceId: The sender's device id.
    ///   - connection: An open transaction on the key store's database.
    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32,
                 in connection: Database) throws -> Data {
        let peerAddress = try ProtocolAddress(name: senderSub, deviceId: deviceId)
        let stores = store.stores(on: connection)
        switch type {
        case .preKey:
            return try signalDecryptPreKey(
                message: PreKeySignalMessage(bytes: ciphertext),
                from: peerAddress,
                localAddress: localAddress,
                sessionStore: stores,
                identityStore: stores,
                preKeyStore: stores,
                signedPreKeyStore: stores,
                kyberPreKeyStore: stores,
                context: NullContext())
        case .normal:
            return try signalDecrypt(
                message: SignalMessage(bytes: ciphertext),
                from: peerAddress,
                to: localAddress,
                sessionStore: stores,
                identityStore: stores,
                context: NullContext())
        }
    }
}

enum MessageCryptoError: Error {
    /// libsignal encrypted a message but no identity key is stored for its recipient.
    case recipientKeyMissing
}
