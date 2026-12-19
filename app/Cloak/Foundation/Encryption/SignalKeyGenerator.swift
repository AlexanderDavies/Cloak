import Foundation
import LibSignalClient

/// Generates a device's Signal key material on-device (app/CLAUDE.md encryption boundary).
/// Pure local computation — no network, no backend, no hosted AI.
enum SignalKeyGenerator {
    /// Generates the identity key pair, one signed prekey, and `oneTimeCount` one-time prekeys.
    ///
    /// - Parameters:
    ///   - oneTimeCount: Number of one-time prekeys to generate (typically 100).
    ///   - firstOneTimeId: Id of the first one-time prekey (see ``oneTimePreKeys(count:firstId:)``).
    /// - Returns: A complete `GeneratedDeviceKeys` bundle ready for storage and publication.
    /// - Throws: Never in practice (libsignal key generation is infallible on supported platforms),
    ///   but the signature is `throws` so callers can propagate any future errors without API churn.
    /// Largest one-time prekey id; ids wrap back to 1 after it (Signal keeps prekey ids to 24 bits).
    static let maxOneTimePreKeyId: UInt32 = 0xFF_FFFF

    /// `count` new one-time prekeys with consecutive ids from `firstId`, wrapping after
    /// ``maxOneTimePreKeyId``.
    static func oneTimePreKeys(count: Int, firstId: UInt32) -> [OneTimePreKeyRecord] {
        (0..<count).map { offset in
            let id = (UInt64(firstId) - 1 + UInt64(offset)) % UInt64(maxOneTimePreKeyId) + 1
            return OneTimePreKeyRecord(id: UInt32(id), keyPair: PrivateKey.generate())
        }
    }

    static func generate(oneTimeCount: Int, firstOneTimeId: UInt32 = 1) throws -> GeneratedDeviceKeys {
        let identityKeyPair = IdentityKeyPair.generate()
        let registrationId = UInt32.random(in: 1...0x3FFF)

        let signedKeyPair = PrivateKey.generate()
        let signedId: UInt32 = 1
        // Sign the serialized public key bytes with the identity private key.
        // generateSignature(message:) returns Data; verifySignature accepts ContiguousBytes.
        let signature = identityKeyPair.privateKey.generateSignature(
            message: signedKeyPair.publicKey.serialize())

        let oneTimePreKeys = oneTimePreKeys(count: oneTimeCount, firstId: firstOneTimeId)

        // PQXDH: generate a last-resort ML-KEM-1024 (Kyber) prekey and sign it with the
        // identity private key, using the same XEdDSA signing call as the signed EC prekey.
        let kyberPair = KEMKeyPair.generate()
        let kyberPreKeyId: UInt32 = 1
        let kyberSignature = identityKeyPair.privateKey.generateSignature(
            message: kyberPair.publicKey.serialize())

        return GeneratedDeviceKeys(
            registrationId: registrationId,
            identityKeyPair: identityKeyPair,
            signedPreKey: SignedPreKeyRecord(id: signedId, keyPair: signedKeyPair),
            signedPreKeySignature: signature,
            oneTimePreKeys: oneTimePreKeys,
            kyberPreKey: kyberPair,
            kyberPreKeyId: kyberPreKeyId,
            kyberPreKeySignature: kyberSignature)
    }
}
