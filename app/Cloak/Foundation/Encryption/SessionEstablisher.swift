import Foundation
import LibSignalClient
import OSLog

/// Establishes an outbound PQXDH session with a remote peer from a `RemotePreKeyBundle`.
///
/// The initiator role: decodes the bundle's public fields, constructs a libsignal `PreKeyBundle`,
/// and calls `processPreKeyBundle`, which verifies both the signed-EC-prekey and Kyber-prekey
/// signatures internally and writes the resulting `SessionRecord` into the store.
protocol SessionEstablishing: Sendable {
    /// Builds a libsignal PreKeyBundle from the remote bundle and runs PQXDH, establishing an
    /// initiator session for `recipientSub` in the store. Throws if a prekey signature is invalid, and
    /// ``IdentityKeyMismatchError`` if another identity key is stored for the contact.
    func establishOutbound(with bundle: RemotePreKeyBundle, recipientSub: String) throws

    /// Starts a new session with a contact whose keys changed, accepting the bundle's identity key. The new key, the
    /// session and the change are saved together, or not at all when a prekey signature is invalid.
    func replaceSession(with bundle: RemotePreKeyBundle, recipientSub: String) throws

    /// Whether the store has a Signal session for `(recipientSub, deviceId)` that can be used for sending. libsignal
    /// refuses one that the contact has not answered for 30 days.
    /// Callers use this to avoid re-running X3DH for a peer they already have a session with
    /// (which would consume another one-time prekey and reset the Double-Ratchet state).
    func hasSession(recipientSub: String, deviceId: UInt32) -> Bool

    /// The contact's stored public identity key (33 bytes), the only one messages are made for.
    func storedKey(recipientSub: String, deviceId: UInt32) throws -> Data?
}

struct SessionEstablisher: SessionEstablishing {
    private static let log = Log.logger(category: "encryption")

    let store: SignalKeyStore
    /// This device's address: `ProtocolAddress(name: mySub, deviceId: 1)`.
    let localAddress: ProtocolAddress
    var now: @Sendable () -> Date = { Date() }

    func hasSession(recipientSub: String, deviceId: UInt32) -> Bool {
        guard let address = try? ProtocolAddress(name: recipientSub, deviceId: deviceId) else {
            return false
        }
        // A load that throws reads as "no session", as before: the caller establishes a fresh one.
        do {
            let session = try store.exclusively { try store.loadSession(for: address, context: NullContext()) }
            // No demand on post-quantum steps (0), only what encrypting needs.
            return session?.hasCurrentState(requirePqRatio: 0, now: now()) ?? false
        } catch {
            Self.log.error("Session load failed \(Log.kind(of: error), privacy: .public)")
            return false
        }
    }

    func establishOutbound(with bundle: RemotePreKeyBundle, recipientSub: String) throws {
        let remoteAddress = try ProtocolAddress(name: recipientSub, deviceId: bundle.deviceId)
        let libBundle = try buildPreKeyBundle(from: bundle)
        try IdentityKeyMismatchError.mapping {
            try store.exclusively {
                try processPreKeyBundle(
                    libBundle,
                    for: remoteAddress,
                    ourAddress: localAddress,
                    sessionStore: store,
                    identityStore: store,
                    now: now(),
                    context: NullContext())
            }
        }
    }

    func storedKey(recipientSub: String, deviceId: UInt32) throws -> Data? {
        let address = try ProtocolAddress(name: recipientSub, deviceId: deviceId)
        return try store.exclusively { try store.identity(for: address, context: NullContext())?.serialize() }
    }

    func replaceSession(with bundle: RemotePreKeyBundle, recipientSub: String) throws {
        let remoteAddress = try ProtocolAddress(name: recipientSub, deviceId: bundle.deviceId)
        let libBundle = try buildPreKeyBundle(from: bundle)
        try store.replaceSession(with: remoteAddress, accepting: libBundle.identityKey) { staging in
            try processPreKeyBundle(
                libBundle,
                for: remoteAddress,
                ourAddress: localAddress,
                sessionStore: staging,
                identityStore: staging,
                now: now(),
                context: NullContext())
        }
    }
}

// MARK: - Private bundle construction

private func buildPreKeyBundle(from bundle: RemotePreKeyBundle) throws -> PreKeyBundle {
    let identityKey = try IdentityKey(bytes: decoded(bundle.identityKey, field: "identityKey"))
    let signedPKData = try decoded(bundle.signedPreKey.publicKey, field: "signedPreKey.publicKey")
    let signedPrekey = try LibSignalClient.PublicKey(signedPKData)
    let signedSig = try decoded(bundle.signedPreKey.signature, field: "signedPreKey.signature")
    let kyberPrekey = try KEMPublicKey(decoded(bundle.kyberPreKey.publicKey, field: "kyberPreKey.publicKey"))
    let kyberSig = try decoded(bundle.kyberPreKey.signature, field: "kyberPreKey.signature")

    if let otp = bundle.oneTimePreKey {
        let otpKey = try LibSignalClient.PublicKey(decoded(otp.publicKey, field: "oneTimePreKey.publicKey"))
        return try PreKeyBundle(
            registrationId: bundle.registrationId,
            deviceId: bundle.deviceId,
            prekeyId: otp.keyId,
            prekey: otpKey,
            signedPrekeyId: bundle.signedPreKey.keyId,
            signedPrekey: signedPrekey,
            signedPrekeySignature: signedSig,
            identity: identityKey,
            kyberPrekeyId: bundle.kyberPreKey.keyId,
            kyberPrekey: kyberPrekey,
            kyberPrekeySignature: kyberSig)
    }
    return try PreKeyBundle(
        registrationId: bundle.registrationId,
        deviceId: bundle.deviceId,
        signedPrekeyId: bundle.signedPreKey.keyId,
        signedPrekey: signedPrekey,
        signedPrekeySignature: signedSig,
        identity: identityKey,
        kyberPrekeyId: bundle.kyberPreKey.keyId,
        kyberPrekey: kyberPrekey,
        kyberPrekeySignature: kyberSig)
}

/// Decodes a base64 string, throwing `SessionEstablisherError.invalidBase64Field` on failure.
private func decoded(_ base64: String, field: String) throws -> Data {
    guard let data = Data(base64Encoded: base64) else {
        throw SessionEstablisherError.invalidBase64Field(field)
    }
    return data
}

// MARK: - Errors

enum SessionEstablisherError: Error {
    /// A base64-encoded field in the remote bundle could not be decoded.
    case invalidBase64Field(String)
}
