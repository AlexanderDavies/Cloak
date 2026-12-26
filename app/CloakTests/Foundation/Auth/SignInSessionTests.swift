// One suite for one actor, sharing its fakes and helpers.
// swiftlint:disable file_length
import Foundation
import Testing
@testable import Cloak

@Suite(.timeLimit(.minutes(1))) struct SignInSessionTests {
    private let clock = FakeClock()
    private let background = FakeBackgroundTime()
    private let permission = FakeSavePermission()

    private func session(_ service: FakeTokenService, _ store: FakeSignInStore) -> SignInSession {
        let clock = clock
        let permission = permission
        return SignInSession(service: service, store: store, background: background,
                             canSave: { await permission.answer() }, now: { clock.read() })
    }

    /// Tokens named after `name`, by default far from expiry.
    private func tokens(_ name: String, expiresIn seconds: TimeInterval = 300) -> AuthTokens {
        AuthTokens(accessToken: "access-\(name)", refreshToken: "refresh-\(name)",
                   accessTokenExpiry: clock.date.addingTimeInterval(seconds))
    }

    // MARK: - Renewing

    @Test func freshToken_isReturnedWithoutRenewal() async throws {
        let service = FakeTokenService()
        let session = session(service, FakeSignInStore())
        await session.restore(tokens("old", expiresIn: 31))

        #expect(try await session.token() == "access-old")
        #expect(await service.renewals.isEmpty)
    }

    @Test("spec:sign-in-session/expiring-token-is-renewed-first")
    func expiringToken_isRenewedAndSaved_beforeUse() async throws {
        let old = tokens("old", expiresIn: 30)
        let service = FakeTokenService([.success(tokens("new"))])
        let store = FakeSignInStore(saved: old)
        let session = session(service, store)
        await session.restore(old)

        let token = try await session.token()

        #expect(token == "access-new")
        #expect(store.saved == tokens("new"))
        #expect(await service.renewals == [old])
        #expect(await background.runs == 1)
    }

    @Test("spec:sign-in-session/concurrent-requests-share-one-renewal")
    func concurrentRequests_renewOnce() async throws {
        let service = FakeTokenService(gated: true)
        let session = session(service, FakeSignInStore())
        await session.restore(tokens("old", expiresIn: 0))

        let answers = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<10 { group.addTask { try await session.token() } }
            // Each request reads the clock as it arrives, so all ten are waiting before the reply comes.
            await clock.waitForReads(10)
            await service.waitUntilHeld("refresh-old")
            await service.release("refresh-old", with: .success(tokens("new")))
            return try await group.reduce(into: []) { $0.append($1) }
        }

        #expect(answers == Array(repeating: "access-new", count: 10))
        #expect(await service.renewals.count == 1)
    }

    @Test func cancelledCaller_doesNotCancelTheRenewal() async throws {
        let service = FakeTokenService(gated: true)
        let store = FakeSignInStore()
        let session = session(service, store)
        await session.restore(tokens("old", expiresIn: 0))

        let caller = Task { try await session.token() }
        await service.waitUntilHeld("refresh-old")
        caller.cancel()
        await service.release("refresh-old", with: .success(tokens("new")))
        _ = await caller.result

        #expect(store.saved == tokens("new"))
        #expect(try await session.token() == "access-new")
    }

    @Test func replacingAnOldToken_afterARenewal_doesNotRenewAgain() async throws {
        let service = FakeTokenService([.success(tokens("new"))])
        let session = session(service, FakeSignInStore())
        await session.restore(tokens("old"))

        #expect(try await session.token(replacing: "access-old") == "access-new")
        #expect(try await session.token(replacing: "access-old") == "access-new")
        #expect(await service.renewals.count == 1)
    }

    @Test func requestDuringARefusedTokensRenewal_waitsForTheNewToken() async throws {
        let service = FakeTokenService(gated: true)
        let session = session(service, FakeSignInStore())
        await session.restore(tokens("old"))

        async let replaced = session.token(replacing: "access-old")
        await service.waitUntilHeld("refresh-old")
        async let requested = session.token()
        await clock.waitForReads(1)
        await service.release("refresh-old", with: .success(tokens("new")))

        let answers = try await [replaced, requested]
        #expect(answers == ["access-new", "access-new"])
    }

    // MARK: - Saving

    @Test func newSignIn_isSavedAndUsed() async throws {
        let store = FakeSignInStore(saved: tokens("old"))
        let session = session(FakeTokenService(), store)

        await session.begin(tokens("new"))

        #expect(store.saved == tokens("new"))
        #expect(try await session.token() == "access-new")
    }

    @Test func restoredSignIn_isNotSaved() async {
        let store = FakeSignInStore()

        await session(FakeTokenService(), store).restore(tokens("old"))

        #expect(store.saved == nil)
    }

    @Test func deleteSaved_keepsTheRunningSession() async throws {
        let store = FakeSignInStore(saved: tokens("old"))
        let session = session(FakeTokenService(), store)
        await session.restore(tokens("old"))

        await session.deleteSaved()

        #expect(store.saved == nil)
        #expect(try await session.token() == "access-old")
    }

    @Test func deleteSaved_whileANewSignInWaitsToSave_staysDeleted() async throws {
        let store = FakeSignInStore(saved: tokens("old"))
        let session = session(FakeTokenService(), store)
        await permission.holdNext()
        async let beginning: Void = session.begin(tokens("new"))
        await permission.waitUntilHeld()

        await session.deleteSaved()
        await permission.release()
        await beginning

        #expect(store.saved == nil)
        #expect(try await session.token() == "access-new")
    }

    @Test func deleteSaved_whileARenewalWaitsToSave_staysDeleted_untilTheNextRenewal() async throws {
        let store = FakeSignInStore(saved: tokens("old", expiresIn: 0))
        let session = session(
            FakeTokenService([.success(tokens("new", expiresIn: 0)), .success(tokens("newer"))]), store)
        await session.restore(tokens("old", expiresIn: 0))
        await permission.holdNext()
        async let waiting = session.token()
        await permission.waitUntilHeld()

        await session.deleteSaved()
        await permission.release()

        #expect(try await waiting == "access-new")
        #expect(store.saved == nil)
        #expect(try await session.token() == "access-newer")
        #expect(store.saved == tokens("newer"))
    }

    @Test("spec:sign-in-session/failed-save-keeps-the-running-session")
    func failedSave_keepsRunning_andDeletesOutdatedCopy() async throws {
        let old = tokens("old", expiresIn: 0)
        let store = FakeSignInStore(saved: old)
        store.failSaves()
        let session = session(FakeTokenService([.success(tokens("new"))]), store)
        await session.restore(old)

        #expect(try await session.token() == "access-new")
        #expect(try await session.token() == "access-new")
        #expect(store.saved == nil)
    }

    @Test func failedSaveAndDelete_keepsRunning() async throws {
        let old = tokens("old", expiresIn: 0)
        let store = FakeSignInStore(saved: old)
        store.failSaves()
        store.failDeletes()
        let session = session(FakeTokenService([.success(tokens("new"))]), store)
        await session.restore(old)

        #expect(try await session.token() == "access-new")
        #expect(try await session.token() == "access-new")
    }

    @Test func cannotSave_deletesAnySavedCopy() async throws {
        let store = FakeSignInStore(saved: tokens("old"))
        await permission.set(false)
        let session = session(FakeTokenService(), store)

        await session.begin(tokens("new"))

        #expect(store.saved == nil)
        #expect(try await session.token() == "access-new")
    }

    @Test func saveAllowedLater_savesAtTheNextRenewal() async throws {
        let store = FakeSignInStore()
        await permission.set(false)
        let session = session(FakeTokenService([.success(tokens("new"))]), store)
        await session.begin(tokens("old", expiresIn: 0))
        #expect(store.saved == nil)

        await permission.set(true)
        _ = try await session.token()

        #expect(store.saved == tokens("new"))
    }

    // MARK: - Failing

    @Test("spec:sign-in-session/offline-renewal-stays-signed-in")
    func offlineRenewal_throws_andNextRequestTriesAgain() async throws {
        try await expectNextRequestTriesAgain(after: .offline)
    }

    @Test("spec:sign-in-session/keycloak-outage-stays-signed-in")
    func unavailableRenewal_throws_andNextRequestTriesAgain() async throws {
        try await expectNextRequestTriesAgain(after: .unavailable)
    }

    @Test func otherFailedRenewal_throws_andNextRequestTriesAgain() async throws {
        try await expectNextRequestTriesAgain(after: .failed)
    }

    private func expectNextRequestTriesAgain(after failure: RenewalError) async throws {
        let old = tokens("old", expiresIn: 0)
        let service = FakeTokenService([.failure(failure), .success(tokens("new"))])
        let store = FakeSignInStore(saved: old)

        let endings = try await countEndings(of: session(service, store)) { session in
            await session.restore(old)
            await #expect(throws: failure) { try await session.token() }
            #expect(store.saved == old)
            let token = try await session.token()
            #expect(token == "access-new")
        }

        #expect(await service.renewals == [old, old])
        #expect(endings == 0)
    }

    @Test func rejectedRenewal_deletesSavedCopy_andSignalsOnce() async throws {
        let old = tokens("old", expiresIn: 0)
        let service = FakeTokenService([.failure(.rejected)])
        let store = FakeSignInStore(saved: old)

        let endings = try await countEndings(of: session(service, store)) { session in
            await session.restore(old)
            await #expect(throws: RenewalError.rejected) { try await session.token() }
            await #expect(throws: RenewalError.rejected) { try await session.token() }
            await #expect(throws: RenewalError.rejected) { try await session.token(replacing: "access-old") }
        }

        #expect(store.saved == nil)
        #expect(await service.renewals.count == 1)
        #expect(endings == 1)
    }
}

/// A newer sign-in always wins over what an older one's renewal brings back.
extension SignInSessionTests {
    @Test(arguments: [
        .success(AuthTokens(
            accessToken: "access-late", refreshToken: "refresh-late", accessTokenExpiry: .distantFuture)),
        .failure(.rejected),
        .failure(.offline)
    ] as [FakeTokenService.Reply])
    func renewalFinishingAfterANewSignIn_doesNotReplaceIt(late: FakeTokenService.Reply) async throws {
        let service = FakeTokenService(gated: true)
        let store = FakeSignInStore()

        let endings = try await countEndings(of: session(service, store)) { session in
            await session.restore(tokens("old", expiresIn: 0))
            async let waiting = session.token()
            await service.waitUntilHeld("refresh-old")
            await session.begin(tokens("new"))
            await service.release("refresh-old", with: late)

            // The request that was waiting carries on with the new sign-in.
            let answers = try await [waiting, session.token()]
            #expect(answers == ["access-new", "access-new"])
        }

        #expect(store.saved == tokens("new"))
        #expect(endings == 0)
    }

    @Test func rejectionArrivingAfterARestore_doesNotEndIt() async throws {
        let service = FakeTokenService(gated: true)
        let store = FakeSignInStore(saved: tokens("restored"))

        let endings = try await countEndings(of: session(service, store)) { session in
            await session.restore(tokens("old", expiresIn: 0))
            async let waiting = session.token()
            await service.waitUntilHeld("refresh-old")
            await session.restore(tokens("restored"))
            await service.release("refresh-old", with: .failure(.rejected))

            let token = try await waiting
            #expect(token == "access-restored")
        }

        #expect(store.saved == tokens("restored"))
        #expect(endings == 0)
    }

    @Test func oldRenewalFinishing_leavesTheNewSignInsRenewalShared() async throws {
        let service = FakeTokenService(gated: true)
        let session = session(service, FakeSignInStore())
        await session.restore(tokens("old", expiresIn: 0))
        async let first = session.token()
        await service.waitUntilHeld("refresh-old")
        await session.begin(tokens("new", expiresIn: 0))
        async let second = session.token()
        await service.waitUntilHeld("refresh-new")

        // `first` reads the clock again once the old renewal is over, then joins the new sign-in's renewal.
        await service.release("refresh-old", with: .failure(.rejected))
        await clock.waitForReads(3)
        await service.release("refresh-new", with: .success(tokens("renewed")))

        let answers = try await [first, second]
        #expect(answers == ["access-renewed", "access-renewed"])
        #expect(await service.renewals.count == 2)
    }

    @Test func newSignInDuringARenewalsSaveCheck_isNotOverwritten() async throws {
        let store = FakeSignInStore()
        let session = session(FakeTokenService([.success(tokens("late"))]), store)
        await session.restore(tokens("old", expiresIn: 0))
        await permission.holdNext()
        async let waiting = session.token()
        await permission.waitUntilHeld()

        await session.begin(tokens("new"))
        await permission.release()

        let token = try await waiting
        #expect(token == "access-new")
        #expect(store.saved == tokens("new"))
    }

    @Test func renewalDuringANewSignInsSaveCheck_isNotOverwritten() async throws {
        let store = FakeSignInStore()
        let session = session(FakeTokenService([.success(tokens("renewed"))]), store)
        let new = tokens("new", expiresIn: 0)
        await permission.holdNext()
        async let beginning: Void = session.begin(new)
        await permission.waitUntilHeld()

        #expect(try await session.token() == "access-renewed")
        await permission.release()
        await beginning

        #expect(store.saved == tokens("renewed"))
    }
}

/// Signing out empties the session for good, then tells Keycloak.
extension SignInSessionTests {
    @Test("spec:sign-in-session/only-this-sign-in-ends")
    func signOut_endsThisSignInInKeycloak() async {
        let service = FakeTokenService(end: .success(()))
        let store = FakeSignInStore(saved: tokens("old"))
        let session = session(service, store)
        await session.restore(tokens("old"))

        let ending = await session.signOut()

        #expect(store.saved == nil)
        await #expect(throws: RenewalError.rejected) { try await session.token() }
        await ending.value
        #expect(await service.ended == [tokens("old")])
    }

    @Test func signOut_runsInBackgroundTime() async {
        let session = session(FakeTokenService(end: .success(())), FakeSignInStore())
        await session.restore(tokens("old"))

        await session.signOut().value

        #expect(await background.runs == 1)
    }

    @Test(arguments: [RenewalError.offline, .unavailable])
    func failedEnd_isSwallowed(failure: RenewalError) async {
        let service = FakeTokenService(end: .failure(failure))
        let store = FakeSignInStore(saved: tokens("old"))
        let session = session(service, store)
        await session.restore(tokens("old"))

        await session.signOut().value

        #expect(await service.ended == [tokens("old")])
        #expect(store.saved == nil)
    }

    @Test("spec:sign-in-session/renewal-in-progress-is-not-saved")
    func signOutDuringRenewal_savesNothing_andEndsTheNewTokens() async {
        let service = FakeTokenService(gated: true, end: .success(()))
        await expectSignOutDuringRenewal(of: service, finishing: .success(tokens("new")))
        #expect(await service.ended == [tokens("new")])
    }

    @Test func signOutDuringRejectedRenewal_endsNothing() async {
        let service = FakeTokenService(gated: true)
        await expectSignOutDuringRenewal(of: service, finishing: .failure(.rejected))
        #expect(await service.ended.isEmpty)
    }

    @Test func signOutDuringLostRenewal_triesTheOldTokens() async {
        let service = FakeTokenService(gated: true, end: .success(()))
        await expectSignOutDuringRenewal(of: service, finishing: .failure(.offline))
        #expect(await service.ended == [tokens("old", expiresIn: 0)])
    }

    /// Signs out while `old` is being renewed; the renewal finishes with `reply` only afterwards.
    private func expectSignOutDuringRenewal(
        of service: FakeTokenService, finishing reply: FakeTokenService.Reply
    ) async {
        let old = tokens("old", expiresIn: 0)
        let store = FakeSignInStore(saved: old)
        let session = session(service, store)
        await session.restore(old)
        let waiting = Task { try await session.token() }
        await service.waitUntilHeld("refresh-old")

        let ending = await session.signOut()
        #expect(store.saved == nil)
        await service.release("refresh-old", with: reply)
        await ending.value

        await #expect(throws: RenewalError.rejected) { try await waiting.value }
        #expect(store.saved == nil)
    }

    @Test func signOutDuringSaveCheck_savesNothing() async {
        let store = FakeSignInStore()
        let session = session(FakeTokenService(end: .success(())), store)
        await permission.holdNext()
        async let beginning: Void = session.begin(tokens("new"))
        await permission.waitUntilHeld()

        await session.signOut()
        await permission.release()
        await beginning

        #expect(store.saved == nil)
    }

    @Test func afterSignOut_oldSession_leavesTheStoreAlone() async throws {
        let service = FakeTokenService(end: .success(()))
        let store = FakeSignInStore()
        let session = session(service, store)
        await session.restore(tokens("old"))
        await session.signOut().value
        let other = tokens("other")
        try store.save(other)

        await session.deleteSaved()
        await session.begin(tokens("late"))
        await session.restore(tokens("late"))
        await session.signOut().value

        #expect(store.saved == other)
        await #expect(throws: RenewalError.rejected) { try await session.token() }
        #expect(await service.ended == [tokens("old")])
    }

    @Test func signOut_finishesEndings_withoutAnEnding() async throws {
        let session = session(FakeTokenService(end: .success(())), FakeSignInStore())

        let endings = try await countEndings(of: session) { session in
            await session.restore(tokens("old"))
            await session.signOut()
        }

        #expect(endings == 0)
        // Held until here, so it was not letting go of the session that finished the stream.
        withExtendedLifetime(session) {}
    }
}
