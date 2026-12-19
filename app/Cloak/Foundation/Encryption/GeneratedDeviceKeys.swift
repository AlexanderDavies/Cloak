import Foundation
import LibSignalClient

/// One one-time prekey: a libsignal key id + key pair.
struct OneTimePreKeyRecord {
    let id: UInt32
    let keyPair: PrivateKey
}

/// A signed prekey: id and key pair. The identity-key signature is held in `GeneratedDeviceKeys`.
struct SignedPreKeyRecord {
    let id: UInt32
    let keyPair: PrivateKey
}

/// All freshly generated device key material (private + public). Private keys are persisted by
/// the Signal key stores; the public bundle is uploaded to the server (see `PublicKeyBundle`).
struct GeneratedDeviceKeys {
    let registrationId: UInt32
    let identityKeyPair: IdentityKeyPair
    let signedPreKey: SignedPreKeyRecord
    /// Signature of `signedPreKey.keyPair.publicKey` by the identity private key. (`Data`)
    let signedPreKeySignature: Data
    let oneTimePreKeys: [OneTimePreKeyRecord]
    /// Last-resort ML-KEM-1024 (Kyber) key pair (PQXDH).
    let kyberPreKey: KEMKeyPair
    /// Key identifier for the Kyber prekey; non-zero.
    let kyberPreKeyId: UInt32
    /// XEdDSA signature of `kyberPreKey.publicKey.serialize()` by the identity private key.
    let kyberPreKeySignature: Data
}

extension GeneratedDeviceKeys {
    /// The same identity, signed prekey and Kyber prekey with a different set of one-time prekeys.
    func replacingOneTimePreKeys(_ oneTimePreKeys: [OneTimePreKeyRecord]) -> GeneratedDeviceKeys {
        GeneratedDeviceKeys(
            registrationId: registrationId,
            identityKeyPair: identityKeyPair,
            signedPreKey: signedPreKey,
            signedPreKeySignature: signedPreKeySignature,
            oneTimePreKeys: oneTimePreKeys,
            kyberPreKey: kyberPreKey,
            kyberPreKeyId: kyberPreKeyId,
            kyberPreKeySignature: kyberPreKeySignature)
    }
}
