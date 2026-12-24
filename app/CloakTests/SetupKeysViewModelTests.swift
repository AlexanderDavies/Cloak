import Testing
import Foundation
@testable import Cloak

@Suite @MainActor struct SetupKeysViewModelTests {
    private typealias MemoryState = DeviceRegistrationServiceTests.MemoryState
    private typealias MockVault = DeviceRegistrationServiceTests.MockVault
    private typealias MockPublisher = DeviceRegistrationServiceTests.MockPublisher

    @Test("spec:onboarding/setup-reaches-ready")
    func reachesReadyOnSuccess() async {
        let svc = DeviceRegistrationService(
            publisher: MockPublisher(), vault: MockVault(), state: MemoryState(), oneTimeCount: 3)
        let model = SetupKeysViewModel(registration: svc, tokens: FakeAccessTokens())
        await model.run()
        #expect(model.phase == .ready)
    }

    @Test("spec:onboarding/failed-setup-shows-failed")
    func reachesFailedOnPublishError() async {
        let pub = MockPublisher()
        await pub.setFail(true)
        let svc = DeviceRegistrationService(
            publisher: pub, vault: MockVault(), state: MemoryState(), oneTimeCount: 3)
        let model = SetupKeysViewModel(registration: svc, tokens: FakeAccessTokens())
        await model.run()
        #expect(model.phase == .failed)
    }

    @Test("spec:onboarding/retry-after-failure-reaches-ready")
    func retryAfterFailureReachesReady() async {
        // Same state object so a successful retry marks it registered; flip the publisher to succeed.
        let pub = MockPublisher()
        await pub.setFail(true)
        let state = MemoryState()
        let svc = DeviceRegistrationService(
            publisher: pub, vault: MockVault(), state: state, oneTimeCount: 3)
        let model = SetupKeysViewModel(registration: svc, tokens: FakeAccessTokens())
        await model.run()
        #expect(model.phase == .failed)

        await pub.setFail(false)
        await model.run()
        #expect(model.phase == .ready)
    }

    @Test("spec:device-keys/unreadable-registration-state-stops-registration")
    func unreadableFlag_run_failsWithRetryAndGeneratesNothing() async {
        let pub = MockPublisher(); let vault = MockVault(); let state = MemoryState()
        state.readError = NSError(domain: "store", code: 26)
        let svc = DeviceRegistrationService(
            publisher: pub, vault: vault, state: state, oneTimeCount: 3)
        let model = SetupKeysViewModel(registration: svc, tokens: FakeAccessTokens())

        await model.run()

        #expect(model.phase == .failed)
        #expect(vault.persistCount == 0)
        #expect(await pub.publishCount == 0)
    }
}
