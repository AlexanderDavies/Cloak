import Foundation
import Testing
@testable import Cloak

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

    @Test func failedDeleteOfTheSavedCopy_stillSignsOut() async {
        let service = FakeTokenService(end: .success(()))
        let store = FakeSignInStore(saved: tokens("old"))
        store.failDeletes()
        let session = session(service, store)
        await session.restore(tokens("old"))

        let ending = await session.signOut()

        await #expect(throws: RenewalError.rejected) { try await session.token() }
        await ending.value
        #expect(await service.ended == [tokens("old")])
    }

    /// The app may be suspended before the renewal is over, so the wait for it needs the time too.
    @Test func signOutDuringRenewal_asksForBackgroundTimeBeforeTheRenewalIsOver() async {
        let old = tokens("old", expiresIn: 0)
        let service = FakeTokenService(gated: true, end: .success(()))
        let watched = await WatchedBackgroundTime()
        let session = session(service, FakeSignInStore(saved: old), background: watched)
        await session.restore(old)
        let waiting = Task { try await session.token() }
        await service.waitUntilHeld("refresh-old")

        let ending = await session.signOut()
        // One run is the renewal's, the other the sign-out's.
        await watched.started.wait(for: 2)

        #expect(await watched.started.count == 2)
        await service.release("refresh-old", with: .success(tokens("new")))
        await ending.value
        _ = await waiting.result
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
