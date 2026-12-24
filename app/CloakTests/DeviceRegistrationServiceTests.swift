import Testing
import Foundation
@testable import Cloak

@Suite struct DeviceRegistrationServiceTests {
    actor MockPublisher: DeviceKeyPublisher {
        var publishCount = 0
        var shouldFail = false
        func publish(_ bundle: PublicKeyBundle, accessToken: String) async throws {
            publishCount += 1
            if shouldFail { throw NSError(domain: "x", code: 1) }
        }
        func setFail(_ value: Bool) { shouldFail = value }
    }

    /// In-memory `RegistrationState` — reused by `SetupKeysViewModelTests` (E8).
    final class MemoryState: RegistrationState, @unchecked Sendable {
        var registered = false
        var readError: Error?
        func isRegistered() throws -> Bool {
            if let readError { throw readError }
            return registered
        }
        func markRegistered() { registered = true }
    }

    /// In-memory `DeviceKeyVault` recording persist calls — reused by E8b.
    final class MockVault: DeviceKeyVault, @unchecked Sendable {
        var persistCount = 0
        var lastKeys: GeneratedDeviceKeys?
        var identityPresent = false
        func persist(_ keys: GeneratedDeviceKeys) throws {
            persistCount += 1
            lastKeys = keys
        }
        func hasIdentity() -> Bool { identityPresent }
        func storedKeys() throws -> GeneratedDeviceKeys? {
            lastKeys?.replacingOneTimePreKeys([])
        }
        func nextOneTimePreKeyId() throws -> UInt32 {
            (lastKeys?.oneTimePreKeys.last?.id ?? 0) + 1
        }
    }

    @Test("spec:device-keys/first-run-generates-and-publishes-keys")
    func firstRun_generatesPersistsPublishesMarks() async throws {
        let pub = MockPublisher(); let vault = MockVault(); let state = MemoryState()
        let svc = DeviceRegistrationService(
            publisher: pub, vault: vault, state: state, oneTimeCount: 5)
        try await svc.ensureRegistered(tokens: FakeAccessTokens())
        #expect(state.registered)
        #expect(vault.persistCount == 1)
        #expect(await pub.publishCount == 1)
    }

    @Test("spec:device-keys/registered-device-does-not-register-again")
    func relaunch_skipsWhenAlreadyRegistered() async throws {
        let pub = MockPublisher(); let vault = MockVault(); let state = MemoryState()
        state.registered = true
        let svc = DeviceRegistrationService(
            publisher: pub, vault: vault, state: state, oneTimeCount: 5)
        try await svc.ensureRegistered(tokens: FakeAccessTokens())
        #expect(vault.persistCount == 0)
        #expect(await pub.publishCount == 0)
    }

    @Test func registeredDevice_asksForNoToken() async throws {
        let state = MemoryState()
        state.registered = true
        let tokens = FakeAccessTokens()
        let svc = DeviceRegistrationService(
            publisher: MockPublisher(), vault: MockVault(), state: state, oneTimeCount: 5)

        try await svc.ensureRegistered(tokens: tokens)

        #expect(await tokens.calls == 0)
    }

    /// Refuses the first publish with 401 and records what each one carried.
    private actor RefusingPublisher: DeviceKeyPublisher {
        private(set) var bundles: [PublicKeyBundle] = []
        private(set) var tokens: [String] = []
        func publish(_ bundle: PublicKeyBundle, accessToken: String) async throws {
            bundles.append(bundle)
            tokens.append(accessToken)
            if bundles.count == 1 { throw HTTPStatusError(status: 401) }
        }
    }

    @Test func refusedPublish_retriesTheSameBundle() async throws {
        let publisher = RefusingPublisher(); let vault = MockVault(); let state = MemoryState()
        let svc = DeviceRegistrationService(publisher: publisher, vault: vault, state: state, oneTimeCount: 5)

        try await svc.ensureRegistered(tokens: FakeAccessTokens())

        let bundles = await publisher.bundles
        try #require(bundles.count == 2)
        #expect(bundles[1] == bundles[0])
        #expect(await publisher.tokens == ["access-old", "access-new"])
        #expect(vault.persistCount == 1)
        #expect(state.registered)
    }

    @Test("spec:device-keys/failed-publish-keeps-the-keys-for-a-retry")
    func failedPublish_persistsKeys_butStaysUnregistered_andThrows() async {
        let pub = MockPublisher(); await pub.setFail(true)
        let vault = MockVault(); let state = MemoryState()
        let svc = DeviceRegistrationService(
            publisher: pub, vault: vault, state: state, oneTimeCount: 5)
        await #expect(throws: (any Error).self) { try await svc.ensureRegistered(tokens: FakeAccessTokens()) }
        #expect(vault.persistCount == 1)
        #expect(state.registered == false)
    }

    @Test("spec:device-keys/unreadable-registration-state-stops-registration")
    func unreadableFlag_generatesAndPublishesNothing_andThrows() async {
        let pub = MockPublisher(); let vault = MockVault(); let state = MemoryState()
        state.readError = NSError(domain: "store", code: 26)
        let svc = DeviceRegistrationService(
            publisher: pub, vault: vault, state: state, oneTimeCount: 5)
        await #expect(throws: (any Error).self) { try await svc.ensureRegistered(tokens: FakeAccessTokens()) }
        #expect(vault.persistCount == 0)
        #expect(await pub.publishCount == 0)
        #expect(state.registered == false)
    }
}
