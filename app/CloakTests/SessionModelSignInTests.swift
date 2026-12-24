import Foundation
import GRDB
import LibSignalClient
import Testing
@testable import Cloak

/// Signing in, whose device it is, and endings.
extension SessionModelTests {
    /// A launched, active app with `alice` signed in and her keys set up.
    private func readyApp(
        owners: any DeviceOwnerStore = FakeDeviceOwnerStore(), service: FakeTokenService
    ) async throws -> SessionScenario {
        let app = SessionScenario(owners: owners, service: service)
        await app.model.launch()
        await app.activate(app.lock)
        await app.signInAndSetUp("alice", database: SetupCompletion.resolve(database: try databaseWithKeys()))
        return app
    }

    // MARK: - Signing in

    @Test("spec:sign-in-session/first-sign-in-owns-the-device")
    func firstSignIn_becomesOwner() async {
        let owners = FakeDeviceOwnerStore()
        let app = SessionScenario(owners: owners)
        await app.model.launch()

        await app.model.signedIn(alice)

        #expect(owners.recorded == "alice")
        #expect(app.store.saved == alice)
        #expect(app.model.stage == .settingUp(sub: "alice"))
        #expect(!app.model.showsSignIn)
        #expect(app.model.notice == nil)
    }

    @Test("spec:sign-in-session/another-account-is-refused")
    func otherAccount_isEnded_notSaved_andExplained() async {
        let owners = FakeDeviceOwnerStore(owner: "alice")
        let app = SessionScenario(owners: owners, service: FakeTokenService(end: .success(())))
        await app.model.launch()
        let bob = AuthTokens.fake(sub: "bob")

        await app.model.signedIn(bob)

        #expect(await app.service.ended == [bob])
        #expect(app.store.saved == nil)
        #expect(app.model.notice == .otherAccount)
        #expect(app.model.stage == .signedOut)
        #expect(app.model.showsSignIn)
        #expect(owners.recorded == "alice")
        await #expect(throws: RenewalError.rejected) { try await app.session.token() }
    }

    @Test func failedEnding_stillRefuses() async {
        let app = SessionScenario(
            owners: FakeDeviceOwnerStore(owner: "alice"), service: FakeTokenService(end: .failure(.offline)))
        await app.model.launch()

        await app.model.signedIn(.fake(sub: "bob"))

        #expect(app.store.saved == nil)
        #expect(app.model.notice == .otherAccount)
        #expect(app.model.stage == .signedOut)
    }

    @Test("spec:sign-in-session/unreadable-owner-refuses-the-sign-in")
    func unreadableOwner_showsStorageError() async {
        let owners = FakeDeviceOwnerStore(owner: "alice")
        owners.failReads()
        let app = SessionScenario(owners: owners, service: FakeTokenService(end: .success(())))
        await app.model.launch()

        await app.model.signedIn(alice)

        #expect(app.model.stage == .storageUnavailable)
        #expect(!app.model.showsSignIn)
        #expect(app.store.saved == nil)
        #expect(await app.service.ended == [alice])
        await #expect(throws: RenewalError.rejected) { try await app.session.token() }
    }

    @Test func ownerWriteFailure_endsTheSignIn_andShowsStorageError() async {
        let owners = FakeDeviceOwnerStore()
        owners.failWrites()
        let app = SessionScenario(owners: owners, service: FakeTokenService(end: .success(())))
        await app.model.launch()

        await app.model.signedIn(alice)

        #expect(await app.service.ended == [alice])
        #expect(app.model.stage == .storageUnavailable)
        #expect(app.store.saved == nil)
    }

    @Test func tokenWithoutSubject_isFailed_andEnded() async {
        let owners = FakeDeviceOwnerStore()
        let app = SessionScenario(owners: owners, service: FakeTokenService(end: .success(())))
        await app.model.launch()
        let nobody = AuthTokens.fake(sub: nil)

        await app.model.signedIn(nobody)

        #expect(await app.service.ended == [nobody])
        #expect(app.model.notice == .failed)
        #expect(app.model.stage == .signedOut)
        #expect(app.store.saved == nil)
        #expect(owners.recorded == nil)
    }

    @Test func newAttempt_clearsTheNotice_soTheSameOneShowsAgain() async {
        let app = SessionScenario(
            owners: FakeDeviceOwnerStore(owner: "alice"), service: FakeTokenService(end: .success(())))
        await app.model.launch()
        await app.model.signedIn(.fake(sub: "bob"))

        app.model.signInStarted()

        #expect(app.model.notice == nil)
        #expect(app.model.showsSignIn)
    }

    @Test func unusableKeysAfterSetup_showTheKeyError() async {
        let app = SessionScenario()
        await app.model.launch()

        await app.signInAndSetUp("alice", database: .keysUnavailable)

        #expect(app.model.stage == .keysUnavailable)
        #expect(!app.model.showsSignIn)
    }

    @Test func setupFinishing_whenNotSettingUp_isIgnored() async {
        let app = SessionScenario()
        await app.model.launch()

        app.model.setupFinished(.keysUnavailable)

        #expect(app.model.stage == .signedOut)
    }

    // MARK: - Endings

    @Test("spec:sign-in-session/rejected-renewal-ends-the-sign-in")
    func rejectedRenewal_showsEndedSignIn_andDeletesSavedCopy() async throws {
        let app = try await readyApp(service: FakeTokenService([.failure(.rejected)]))
        #expect(app.store.saved == alice)

        await app.endSignIn(refusing: alice.accessToken)

        #expect(app.store.saved == nil)
        #expect(app.model.notice == .ended)
        #expect(app.model.showsSignIn)
        #expect(app.model.stage == .ready(sub: "alice"))
        // Nobody is signed in, so there is nothing to lock.
        app.authenticator.answer = false
        await app.leaveAndReturn(after: .seconds(90))
        #expect(!app.lock.isLocked)
        #expect(app.model.showsSignIn)
    }

    @Test("spec:sign-in-session/open-chat-survives-signing-in-again")
    func endedSignIn_keepsTheStage_forTheSameAccount() async throws {
        let app = try await readyApp(service: FakeTokenService([.failure(.rejected)]))
        await app.endSignIn(refusing: alice.accessToken)
        #expect(app.model.stage == .ready(sub: "alice"))
        // The first sign-in is not a return: the screens it opens start their own sync and connection.
        #expect(app.model.signedInAgainCount == 0)
        let again = AuthTokens.fake(sub: "alice", name: "again")

        await app.model.signedIn(again)

        #expect(app.model.signedInAgainCount == 1)
        #expect(app.model.stage == .ready(sub: "alice"))
        #expect(!app.model.showsSignIn)
        #expect(app.model.notice == nil)
        // The screens kept underneath hold this same session, so their next request uses the new sign-in.
        #expect(try await app.session.token() == again.accessToken)
        app.authenticator.answer = false
        await app.leaveAndReturn(after: .seconds(60))
        #expect(app.lock.isLocked)
    }

    @Test func otherAccountAfterEnding_keepsTheStageCovered() async throws {
        let app = try await readyApp(service: FakeTokenService([.failure(.rejected)], end: .success(())))
        await app.endSignIn(refusing: alice.accessToken)

        await app.model.signedIn(.fake(sub: "bob"))

        #expect(app.model.needsSignIn)
        #expect(app.model.showsSignIn)
        #expect(app.model.notice == .otherAccount)
        #expect(app.model.signedInAgainCount == 0)
        #expect(app.model.stage == .ready(sub: "alice"))
        #expect(app.store.saved == nil)
    }

    @Test func unreadableOwnerAfterEnding_showsStorageError_notSignIn() async throws {
        let owners = FakeDeviceOwnerStore()
        let app = try await readyApp(
            owners: owners, service: FakeTokenService([.failure(.rejected)], end: .success(())))
        await app.endSignIn(refusing: alice.accessToken)
        owners.failReads()

        await app.model.signedIn(alice)

        #expect(app.model.stage == .storageUnavailable)
        #expect(!app.model.showsSignIn)
    }

    @Test func endingDuringSetup_startsSetupAgainAfterSigningIn() async {
        let app = SessionScenario(service: FakeTokenService([.failure(.rejected)]))
        await app.model.launch()
        await app.activate(app.lock)
        await app.model.signedIn(alice)
        #expect(app.model.runsSetup)

        await app.endSignIn(refusing: alice.accessToken)
        #expect(!app.model.runsSetup)
        await app.model.signedIn(.fake(sub: "alice", name: "again"))

        #expect(app.model.runsSetup)
    }

    /// A kept screen's request is refused while the new sign-in still waits for its save check.
    @Test func endingWhileSigningIn_staysOnTheSignInScreen() async throws {
        let app = try await readyApp(service: FakeTokenService([.failure(.rejected), .failure(.rejected)]))
        let observing = Task { await app.model.observeEndings() }
        await #expect(throws: RenewalError.rejected) { try await app.session.token(replacing: alice.accessToken) }
        await waitUntil { app.model.needsSignIn }
        let again = AuthTokens.fake(sub: "alice", name: "again")
        await app.saveCheck.holdNext()
        let signingIn = Task { await app.model.signedIn(again) }
        await app.saveCheck.waitUntilHeld()
        #expect(app.model.notice == nil)

        await #expect(throws: RenewalError.rejected) { try await app.session.token(replacing: again.accessToken) }
        await waitUntil { app.model.notice == .ended }
        await app.saveCheck.release()
        await signingIn.value

        expectEnded(app)
        #expect(app.model.signedInAgainCount == 0)
        #expect(app.model.stage == .ready(sub: "alice"))
        observing.cancel()
    }

    /// The same ending, reaching the model only once `signedIn` has finished.
    @Test func endingHeardAfterSigningIn_showsTheSignInScreen() async {
        let app = SessionScenario(service: FakeTokenService([.failure(.rejected)]))
        await app.model.launch()
        await app.saveCheck.holdNext()
        let signingIn = Task { await app.model.signedIn(alice) }
        await app.saveCheck.waitUntilHeld()

        await #expect(throws: RenewalError.rejected) { try await app.session.token(replacing: alice.accessToken) }
        await app.saveCheck.release()
        await signingIn.value
        await app.deliverEndings()

        expectEnded(app)
    }

    @Test func olderSignInsEnding_heardAfterANewSignIn_isIgnored() async throws {
        let app = try await readyApp(service: FakeTokenService([.failure(.rejected)]))
        await #expect(throws: RenewalError.rejected) { try await app.session.token(replacing: alice.accessToken) }
        let again = AuthTokens.fake(sub: "alice", name: "again")
        await app.model.signedIn(again)

        await app.deliverEndings()

        #expect(!app.model.showsSignIn)
        #expect(app.model.notice == nil)
        #expect(app.lock.isSignedIn)
        #expect(try await app.session.token() == again.accessToken)
    }

    private func expectEnded(_ app: SessionScenario, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(app.model.needsSignIn, sourceLocation: sourceLocation)
        #expect(app.model.showsSignIn, sourceLocation: sourceLocation)
        #expect(app.model.notice == .ended, sourceLocation: sourceLocation)
        #expect(!app.lock.isSignedIn, sourceLocation: sourceLocation)
    }

    @Test("spec:sign-in-session/messages-and-keys-survive")
    func signInAgain_keepsMessagesAndIdentity() async throws {
        let database = try databaseWithKeys()
        let state = try GRDBRegistrationState(database: database)
        state.markRegistered()
        let messages = try GRDBMessageRepository(database: database)
        let conversationId = ConversationKey.of(["alice", "bob"])
        try messages.save(StoredMessage(
            messageId: "m1", conversationId: conversationId, peerSub: "bob", isMine: true,
            sentAt: Date(timeIntervalSince1970: 1_700_000_000), body: "hello", status: .sent))
        let app = SessionScenario(
            owners: try GRDBDeviceOwnerStore(database: database), service: FakeTokenService([.failure(.rejected)]))
        await app.model.launch()
        await app.activate(app.lock)
        await app.signInAndSetUp("alice", database: SetupCompletion.resolve(database: database))
        let identityBefore = try #require(try SignalKeyStore.loadLocalIdentity(database)).0.serialize()
        let messagesBefore = try messages.loadThread(conversationId: conversationId)

        await app.endSignIn(refusing: alice.accessToken)
        await app.model.signedIn(.fake(sub: "alice", name: "again"))
        let publisher = DeviceRegistrationServiceTests.MockPublisher()
        try await DeviceRegistrationService(
            publisher: publisher, vault: GRDBDeviceKeyVault(database: database), state: state, oneTimeCount: 1
        ).ensureRegistered(tokens: app.session)

        #expect(try #require(try SignalKeyStore.loadLocalIdentity(database)).0.serialize() == identityBefore)
        #expect(try messages.loadThread(conversationId: conversationId) == messagesBefore)
        #expect(messagesBefore.count == 1)
        #expect(await publisher.publishCount == 0)
    }
}
