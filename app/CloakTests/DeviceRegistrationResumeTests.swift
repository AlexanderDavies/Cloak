import Foundation
import GRDB
import LibSignalClient
import Testing
@testable import Cloak

/// Registration retries against the real encrypted vault: the stored identity is reused and every
/// publish carries one-time prekeys that were never published before.
@Suite struct DeviceRegistrationResumeTests {
    /// Records every bundle it is asked to publish; fails while `failuresLeft > 0`.
    actor RecordingPublisher: DeviceKeyPublisher {
        private(set) var bundles: [PublicKeyBundle] = []
        private var failuresLeft: Int
        init(failures: Int = 0) { failuresLeft = failures }
        func publish(_ bundle: PublicKeyBundle, accessToken: String) async throws {
            bundles.append(bundle)
            if failuresLeft > 0 {
                failuresLeft -= 1
                throw NSError(domain: "publish", code: 503)
            }
        }
    }

    /// A registration flag whose write is lost, as when saving it fails after a successful publish.
    final class LostWriteState: RegistrationState, Sendable {
        func isRegistered() throws -> Bool { false }
        func markRegistered() {}
    }

    private typealias MemoryState = DeviceRegistrationServiceTests.MemoryState

    private func service(
        _ publisher: RecordingPublisher, _ vault: DeviceKeyVault, _ state: RegistrationState
    ) -> DeviceRegistrationService {
        DeviceRegistrationService(publisher: publisher, vault: vault, state: state, oneTimeCount: 3)
    }

    @Test("spec:device-keys/retry-reuses-the-stored-identity")
    func failedPublish_retry_publishesTheStoredIdentity() async throws {
        let publisher = RecordingPublisher(failures: 1)
        let state = MemoryState()
        let registration = service(publisher, GRDBDeviceKeyVault(database: try DatabaseQueue()), state)

        await #expect(throws: (any Error).self) { try await registration.ensureRegistered(tokens: FakeAccessTokens()) }
        try await registration.ensureRegistered(tokens: FakeAccessTokens())

        let bundles = await publisher.bundles
        try #require(bundles.count == 2)
        #expect(bundles[1].identityKey == bundles[0].identityKey)
        #expect(bundles[1].registrationId == bundles[0].registrationId)
        #expect(bundles[1].signedPreKey.publicKey == bundles[0].signedPreKey.publicKey)
        #expect(bundles[1].kyberPreKey.publicKey == bundles[0].kyberPreKey.publicKey)
        #expect(state.registered)
    }

    @Test("spec:device-keys/retry-reuses-the-stored-identity")
    func lostFlagWrite_relaunch_publishesTheStoredIdentity() async throws {
        let publisher = RecordingPublisher()
        let registration = service(publisher, GRDBDeviceKeyVault(database: try DatabaseQueue()), LostWriteState())

        try await registration.ensureRegistered(tokens: FakeAccessTokens())
        try await registration.ensureRegistered(tokens: FakeAccessTokens())

        let bundles = await publisher.bundles
        try #require(bundles.count == 2)
        #expect(bundles[1].identityKey == bundles[0].identityKey)
        #expect(bundles[1].signedPreKey.publicKey == bundles[0].signedPreKey.publicKey)
        #expect(bundles[1].kyberPreKey.publicKey == bundles[0].kyberPreKey.publicKey)
    }

    @Test("spec:device-keys/each-publish-carries-new-one-time-prekeys")
    func republish_usesNewOneTimePreKeys_andKeepsTheEarlierOnes() async throws {
        let queue = try DatabaseQueue()
        let publisher = RecordingPublisher()
        let registration = service(publisher, GRDBDeviceKeyVault(database: queue), LostWriteState())

        try await registration.ensureRegistered(tokens: FakeAccessTokens())
        try await registration.ensureRegistered(tokens: FakeAccessTokens())

        let bundles = await publisher.bundles
        try #require(bundles.count == 2)
        let first = bundles[0].oneTimePreKeys, second = bundles[1].oneTimePreKeys
        #expect(first.map(\.keyId) == [1, 2, 3])
        #expect(second.map(\.keyId) == [4, 5, 6])
        #expect(Set(first.map(\.publicKey)).isDisjoint(with: second.map(\.publicKey)))

        // The earlier private prekeys stay on the device, so a first message already sent with one
        // still decrypts.
        let (identity, registrationId) = try #require(try SignalKeyStore.loadLocalIdentity(queue))
        let store = try SignalKeyStore(database: queue, identity: identity, registrationId: registrationId)
        for prekey in first {
            let record = try store.loadPreKey(id: prekey.keyId, context: NullContext())
            #expect(try record.publicKey().serialize().base64EncodedString() == prekey.publicKey)
        }
    }

    @Test("spec:device-keys/unreadable-registration-state-stops-registration")
    func unreadableStoredKeys_generatesAndPublishesNothing_andThrows() async throws {
        // Unknown is not "none": a failed read must not lead to a new identity.
        let queue = try DatabaseQueue()
        let vault = GRDBDeviceKeyVault(database: queue)
        try vault.persist(try SignalKeyGenerator.generate(oneTimeCount: 1))
        let (identityBefore, _) = try #require(try SignalKeyStore.loadLocalIdentity(queue))
        try await queue.write { try $0.execute(sql: "DROP TABLE kyber_prekey") }
        let publisher = RecordingPublisher()

        await #expect(throws: (any Error).self) {
            try await service(publisher, vault, MemoryState()).ensureRegistered(tokens: FakeAccessTokens())
        }

        #expect(await publisher.bundles.isEmpty)
        let (identityAfter, _) = try #require(try SignalKeyStore.loadLocalIdentity(queue))
        #expect(identityAfter.serialize() == identityBefore.serialize())
    }
}

@Suite struct GRDBDeviceKeyVaultTests {
    @Test func emptyStore_storedKeys_isNil_andIdsStartAtOne() throws {
        let vault = GRDBDeviceKeyVault(database: try DatabaseQueue())

        #expect(try vault.storedKeys() == nil)
        #expect(try vault.nextOneTimePreKeyId() == 1)
    }

    @Test func persistedKeys_storedKeys_returnsTheSameIdentityAndPrekeysWithoutOneTimeKeys() throws {
        let vault = GRDBDeviceKeyVault(database: try DatabaseQueue())
        let keys = try SignalKeyGenerator.generate(oneTimeCount: 2)
        try vault.persist(keys)

        let stored = try #require(try vault.storedKeys())

        #expect(stored.identityKeyPair.serialize() == keys.identityKeyPair.serialize())
        #expect(stored.registrationId == keys.registrationId)
        #expect(stored.signedPreKey.id == keys.signedPreKey.id)
        #expect(stored.signedPreKey.keyPair.serialize() == keys.signedPreKey.keyPair.serialize())
        #expect(stored.signedPreKeySignature == keys.signedPreKeySignature)
        #expect(stored.kyberPreKeyId == keys.kyberPreKeyId)
        #expect(stored.kyberPreKey.publicKey.serialize() == keys.kyberPreKey.publicKey.serialize())
        #expect(stored.kyberPreKeySignature == keys.kyberPreKeySignature)
        #expect(stored.oneTimePreKeys.isEmpty)
    }

    @Test func identityWithoutPrekeys_storedKeys_isNil() throws {
        // Persisting stopped after the identity: it was never published, so it is not reused.
        let queue = try DatabaseQueue()
        let keys = try SignalKeyGenerator.generate(oneTimeCount: 1)
        try SignalKeyStore(database: queue, identity: keys.identityKeyPair, registrationId: 7).saveLocalIdentity()

        #expect(try GRDBDeviceKeyVault(database: queue).storedKeys() == nil)
    }

    @Test func identitySavedOverAnEarlierIdentitysPrekeys_storedKeys_isNil() throws {
        // An older build regenerated on retry and could stop after saving identity B over identity
        // A's prekeys. B's bundle would not verify, and B was never published, so it is not reused.
        let queue = try DatabaseQueue()
        try GRDBDeviceKeyVault(database: queue).persist(try SignalKeyGenerator.generate(oneTimeCount: 1))
        let other = try SignalKeyGenerator.generate(oneTimeCount: 1)
        try SignalKeyStore(database: queue, identity: other.identityKeyPair, registrationId: 9).saveLocalIdentity()

        #expect(try GRDBDeviceKeyVault(database: queue).storedKeys() == nil)
    }

    @Test func persist_movesTheNextIdPastTheLastOneTimePreKey_evenAfterThoseAreUsed() throws {
        let queue = try DatabaseQueue()
        let vault = GRDBDeviceKeyVault(database: queue)
        try vault.persist(try SignalKeyGenerator.generate(oneTimeCount: 3, firstOneTimeId: 10))
        try queue.write { try $0.execute(sql: "DELETE FROM prekey") }

        #expect(try vault.nextOneTimePreKeyId() == 13)
    }

    @Test func keysStoredBeforeTheCounter_nextId_continuesPastTheFirst100() throws {
        let queue = try DatabaseQueue()
        let vault = GRDBDeviceKeyVault(database: queue)
        try vault.persist(try SignalKeyGenerator.generate(oneTimeCount: 3))
        try queue.write { try $0.execute(sql: "DROP TABLE one_time_prekey_counter") }

        #expect(try vault.nextOneTimePreKeyId() == 101)
    }
}
