import Foundation
import GRDB
import LibSignalClient
import Testing
@testable import Cloak

/// Launching, locking and iPhones without a passcode. Signing in and endings are in `SessionModelSignInTests.swift`.
@Suite(.timeLimit(.minutes(1))) @MainActor struct SessionModelTests {
    let alice = AuthTokens.fake(sub: "alice")

    /// An encrypted database holding a registered device's keys.
    func databaseWithKeys() throws -> DatabaseQueue {
        let database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
        try GRDBDeviceKeyVault(database: database).persist(SignalKeyGenerator.generate(oneTimeCount: 1))
        return database
    }

    // MARK: - In front

    /// What is under the cover or the sign-in screen does not count as seen.
    @Test func stage_isInFront_onlyUncoveredAndSignedIn() async {
        let app = SessionScenario(saved: alice, owners: FakeDeviceOwnerStore(owner: "alice"),
                                  service: FakeTokenService([.failure(.rejected)]))
        #expect(!app.model.isStageInFront)
        await app.model.launch()
        #expect(!app.model.isStageInFront)
        await app.activate(app.lock)
        #expect(app.model.isStageInFront)

        app.lock.willDeactivate()
        #expect(!app.model.isStageInFront)
        app.lock.didActivate()
        #expect(app.model.isStageInFront)

        await app.endSignIn(refusing: alice.accessToken)
        #expect(!app.model.isStageInFront)
    }

    // MARK: - Launching

    @Test("spec:app-lock/launch-with-a-saved-sign-in-is-locked")
    func launch_withSavedSignIn_isLocked() async {
        let app = SessionScenario(saved: alice, owners: FakeDeviceOwnerStore(owner: "alice"))
        app.authenticator.answer = false
        #expect(app.model.hidesContent)

        await app.model.launch()
        await app.activate(app.lock)

        #expect(app.lock.isLocked)
        #expect(app.model.hidesContent)
        #expect(!app.model.runsSetup)
        #expect(app.authenticator.prompts == 1)
    }

    @Test("spec:sign-in-session/relaunch-restores-the-sign-in")
    func launch_thenUnlock_reachesConversationsWithoutLogin() async throws {
        let app = SessionScenario(saved: alice, owners: FakeDeviceOwnerStore(owner: "alice"))

        await app.model.launch()
        await app.activate(app.lock)

        #expect(!app.lock.isLocked)
        #expect(!app.model.showsSignIn)
        #expect(app.model.runsSetup)
        #expect(try await app.session.token() == alice.accessToken)
        app.model.setupFinished(SetupCompletion.resolve(database: try databaseWithKeys()))
        #expect(app.model.stage == .ready(sub: "alice"))
    }

    @Test("spec:sign-in-session/history-opens-offline")
    func registeredDeviceOffline_reachesConversations() async throws {
        let database = try databaseWithKeys()
        let state = try GRDBRegistrationState(database: database)
        state.markRegistered()
        let owners = try GRDBDeviceOwnerStore(database: database)
        try owners.setOwner("alice")
        let history = StoredMessage(
            messageId: "m1", conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob", isMine: false,
            sentAt: Date(timeIntervalSince1970: 1_700_000_000), body: "hello", status: .sent)
        let messages = try GRDBMessageRepository(database: database)
        try messages.save(history)
        // Any request would need a renewal, and there is no network for one.
        let app = SessionScenario(
            saved: .fake(sub: "alice", expiresIn: 0), owners: owners, service: FakeTokenService([.failure(.offline)]))
        let publisher = DeviceRegistrationServiceTests.MockPublisher()

        await app.model.launch()
        await app.activate(app.lock)
        let setup = SetupKeysViewModel(
            registration: DeviceRegistrationService(
                publisher: publisher, vault: GRDBDeviceKeyVault(database: database), state: state, oneTimeCount: 1),
            tokens: app.session)
        await setup.run()
        #expect(setup.phase == .ready)
        app.model.setupFinished(SetupCompletion.resolve(database: database))

        #expect(app.model.stage == .ready(sub: "alice"))
        #expect(!app.model.showsSignIn)
        #expect(try messages.latestPerConversation() == [history])
        #expect(await app.service.renewals.isEmpty)
        #expect(await publisher.publishCount == 0)
    }

    @Test func launch_beforeUnlock_makesNoNetworkCall() async {
        let app = SessionScenario(
            saved: .fake(sub: "alice", expiresIn: 0), owners: FakeDeviceOwnerStore(owner: "alice"),
            service: FakeTokenService([.success(.fake(sub: "alice", name: "renewed"))]))
        app.authenticator.answer = nil
        let publisher = DeviceRegistrationServiceTests.MockPublisher()
        let setup = SetupKeysViewModel(
            registration: DeviceRegistrationService(
                publisher: publisher, vault: DeviceRegistrationServiceTests.MockVault(),
                state: DeviceRegistrationServiceTests.MemoryState(), oneTimeCount: 1),
            tokens: app.session)

        await app.model.launch()
        app.lock.didActivate()
        let prompt = Task { await app.lock.promptIfNeeded() }
        await app.authenticator.waitForPrompts(1)

        // Key setup makes the first requests, a renewal and the upload, as soon as the model lets it run.
        if app.model.runsSetup { await setup.run() }
        #expect(await app.service.renewals.isEmpty)
        #expect(await publisher.publishCount == 0)
        app.authenticator.finish(prompt: 1, confirmed: true)
        await prompt.value

        if app.model.runsSetup { await setup.run() }
        #expect(setup.phase == .ready)
        #expect(await app.service.renewals.count == 1)
        #expect(await publisher.publishCount == 1)
    }

    @Test func launch_withNothingSaved_showsSignIn_unlocked() async {
        let app = SessionScenario()

        await app.model.launch()
        await app.activate(app.lock)

        #expect(app.model.stage == .signedOut)
        #expect(app.model.showsSignIn)
        #expect(!app.model.hidesContent)
        #expect(app.model.notice == nil)
        #expect(app.authenticator.prompts == 0)
    }

    @Test func beforeLaunch_activeApp_showsNothing() async {
        let app = SessionScenario()

        await app.activate(app.lock)

        #expect(app.model.hidesContent)
        #expect(!app.model.showsSignIn)
        #expect(!app.model.runsSetup)
    }

    @Test func launchFinishingAfterTheAppIsActive_locksAndPrompts() async {
        let app = SessionScenario(saved: alice, owners: FakeDeviceOwnerStore(owner: "alice"))
        app.authenticator.answer = false
        await app.activate(app.lock)

        await app.model.launch()

        #expect(app.lock.isLocked)
        #expect(app.authenticator.prompts == 1)
    }

    @Test func secondLaunch_restoresNothing() async throws {
        let app = SessionScenario(
            saved: .fake(sub: "alice", expiresIn: 0), owners: FakeDeviceOwnerStore(owner: "alice"),
            service: FakeTokenService([.success(.fake(sub: "alice", name: "renewed"))]))
        app.authenticator.answer = true
        await app.model.launch()
        await app.activate(app.lock)
        let renewed = try await app.session.token()

        await app.model.launch()

        #expect(try await app.session.token() == renewed)
        #expect(!app.lock.isLocked)
    }

    @Test("spec:sign-in-session/reinstalled-app-discards-the-old-sign-in")
    func launch_withNoOwner_deletesSavedSignIn() async {
        let app = SessionScenario(saved: alice)

        await app.model.launch()

        #expect(app.store.saved == nil)
        #expect(app.model.stage == .signedOut)
        #expect(app.model.showsSignIn)
        #expect(!app.lock.isLocked)
    }

    @Test func launch_withAnotherOwnersSignIn_deletesIt() async {
        let app = SessionScenario(saved: alice, owners: FakeDeviceOwnerStore(owner: "bob"))

        await app.model.launch()

        #expect(app.store.saved == nil)
        #expect(app.model.stage == .signedOut)
        await #expect(throws: RenewalError.rejected) { try await app.session.token() }
    }

    @Test("spec:sign-in-session/unreadable-keychain-asks-to-sign-in")
    func launch_withUnreadableKeychain_showsSignIn_andDeletesNothing() async {
        let app = SessionScenario(saved: alice, owners: FakeDeviceOwnerStore(owner: "alice"))
        app.store.failLoads()

        await app.model.launch()

        #expect(app.model.stage == .signedOut)
        #expect(app.model.showsSignIn)
        #expect(app.store.deletes == 0)
        #expect(app.store.saved == alice)
    }

    @Test func launch_withUnreadableOwner_showsStorageError_andDeletesNothing() async {
        let owners = FakeDeviceOwnerStore(owner: "alice")
        owners.failReads()
        let app = SessionScenario(saved: alice, owners: owners)

        await app.model.launch()

        #expect(app.model.stage == .storageUnavailable)
        #expect(!app.model.showsSignIn)
        #expect(app.store.deletes == 0)
        #expect(app.store.saved == alice)
    }

    // MARK: - Locking

    @Test("spec:app-lock/fresh-sign-in-is-not-locked")
    func freshSignIn_isNotLocked() async {
        let app = SessionScenario()
        await app.model.launch()
        await app.activate(app.lock)

        await app.model.signedIn(alice)

        #expect(!app.model.hidesContent)
        #expect(app.model.runsSetup)
        #expect(app.authenticator.prompts == 0)
    }

    @Test("spec:app-lock/unsaved-sign-in-still-locks")
    func failedSave_stillLocksAfterAbsence() async {
        let app = SessionScenario()
        app.store.failSaves()
        app.authenticator.answer = false
        await app.model.launch()
        await app.activate(app.lock)
        await app.model.signedIn(alice)
        #expect(app.store.saved == nil)

        await app.leaveAndReturn(after: .seconds(60))

        #expect(app.lock.isLocked)
    }

    @Test("spec:app-lock/unlocking-returns-to-the-same-place")
    func lockAndUnlock_keepTheStage() async throws {
        let app = SessionScenario()
        await app.model.launch()
        await app.activate(app.lock)
        await app.signInAndSetUp("alice", database: SetupCompletion.resolve(database: try databaseWithKeys()))
        app.authenticator.answer = false

        await app.leaveAndReturn(after: .seconds(70))
        #expect(app.lock.isLocked)
        #expect(app.model.stage == .ready(sub: "alice"))
        app.authenticator.answer = true
        await app.lock.unlock()

        #expect(!app.model.hidesContent)
        #expect(!app.model.showsSignIn)
        #expect(app.model.stage == .ready(sub: "alice"))
    }

    // MARK: - iPhone without a passcode

    @Test("spec:app-lock/sign-in-is-not-saved-without-a-passcode")
    func noPasscode_signsInWithoutSaving() async throws {
        let app = SessionScenario()
        app.authenticator.hasPasscode = false
        await app.model.launch()

        await app.model.signedIn(alice)

        #expect(app.store.saved == nil)
        #expect(app.model.stage == .settingUp(sub: "alice"))
        #expect(try await app.session.token() == alice.accessToken)
    }

    @Test("spec:app-lock/passcode-removed-before-a-launch")
    func launch_withoutPasscode_deletesSavedSignIn() async {
        let app = SessionScenario(saved: alice, owners: FakeDeviceOwnerStore(owner: "alice"))
        app.authenticator.hasPasscode = false

        await app.model.launch()

        #expect(app.store.saved == nil)
        #expect(app.model.stage == .signedOut)
        #expect(app.model.showsSignIn)
        #expect(!app.lock.isLocked)
    }

    @Test("spec:app-lock/passcode-removed-while-running")
    func lockDueWithoutPasscode_carriesOn_andDeletesSavedSignIn() async throws {
        let app = SessionScenario()
        await app.model.launch()
        await app.activate(app.lock)
        await app.model.signedIn(alice)
        #expect(app.store.saved == alice)
        app.authenticator.hasPasscode = false

        await app.leaveAndReturn(after: .seconds(60))
        await app.store.waitForDelete()

        #expect(app.store.saved == nil)
        #expect(!app.model.hidesContent)
        #expect(app.model.stage == .settingUp(sub: "alice"))
        #expect(try await app.session.token() == alice.accessToken)
    }
}
