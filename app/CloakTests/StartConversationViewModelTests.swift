import Testing
import Foundation
@testable import Cloak

@Suite @MainActor struct StartConversationViewModelTests {

    // MARK: - Terminal-state tests (FixedLookupMock returns immediately)

    @Test("spec:user-lookup/found-handle-reaches-ready")
    func resolvableHandleReachesReady() async {
        let recipient = ResolvedRecipient(sub: "user-abc", deviceId: 1)
        let mock = FixedLookupMock(result: .success(recipient))
        let model = StartConversationViewModel(lookup: mock, tokens: FakeAccessTokens())
        model.handle = "alice@example.com"

        await model.resolve()

        #expect(model.state == .ready(recipient))
    }

    @Test("spec:user-lookup/unknown-handle-shows-not-found")
    func notFoundHandleReachesNotFound() async {
        let mock = FixedLookupMock(result: .failure(UserLookupError.notFound))
        let model = StartConversationViewModel(lookup: mock, tokens: FakeAccessTokens())
        model.handle = "unknown@example.com"

        await model.resolve()

        #expect(model.state == .notFound)
    }

    @Test("spec:user-lookup/offline-lookup-says-offline")
    func offlineLookupSaysOffline() async {
        let state = await failedState(throwing: UserLookupError.offline)
        #expect(state == .failed("You're offline. Check your connection and try again."))
    }

    @Test("spec:user-lookup/refused-after-renewal-says-to-try-again")
    func refusedAfterRenewal_saysTryAgain() async {
        let lookup = CapturingLookupMock(result: .failure(UserLookupError.unauthorized))
        let model = StartConversationViewModel(lookup: lookup, tokens: FakeAccessTokens())

        await model.resolve()

        #expect(model.state == .failed("Cloak couldn't confirm your sign-in. Try again in a moment."))
        #expect(lookup.capturedTokens == ["access-old", "access-new"])
    }

    @Test("spec:user-lookup/offline-renewal-says-offline")
    func offlineRenewal_saysOffline() async {
        for state in await statesWhenRenewalFails(with: .offline) {
            #expect(state == .failed("You're offline. Check your connection and try again."))
        }
    }

    @Test("spec:user-lookup/unavailable-sign-in-service-says-try-later")
    func unavailableRenewal_saysTryLater() async {
        for state in await statesWhenRenewalFails(with: .unavailable) {
            #expect(state == .failed("Cloak's server isn't available right now. Try again in a moment."))
        }
    }

    @Test func otherRenewalFailure_showsGenericFailure() async {
        for error in [RenewalError.rejected, .failed] {
            for state in await statesWhenRenewalFails(with: error) {
                #expect(state == .failed("Couldn't look up that person. Try again."))
            }
        }
    }

    @Test("spec:user-lookup/unavailable-server-says-try-later")
    func unavailableLookupSaysTryLater() async {
        let state = await failedState(throwing: UserLookupError.unavailable)
        #expect(state == .failed("Cloak's server isn't available right now. Try again in a moment."))
    }

    @Test("spec:user-lookup/other-failure-shows-a-generic-failure")
    func otherFailureShowsGenericFailure() async {
        struct SomeError: Error {}
        for error: any Error in [UserLookupError.rejected(code: "INVALID_HANDLE", traceId: "t"), SomeError()] {
            let state = await failedState(throwing: error)
            #expect(state == .failed("Couldn't look up that person. Try again."))
        }
    }

    /// The state after each way a lookup comes to need a renewal: its token has expired, or the server refused it.
    private func statesWhenRenewalFails(with error: RenewalError) async -> [StartConversationViewModel.State] {
        var states: [StartConversationViewModel.State] = []
        for expired in [true, false] {
            let model = StartConversationViewModel(
                lookup: FixedLookupMock(result: .failure(UserLookupError.unauthorized)),
                tokens: FakeAccessTokens(failure: error, expired: expired))
            await model.resolve()
            states.append(model.state)
        }
        return states
    }

    private func failedState(throwing error: any Error) async -> StartConversationViewModel.State {
        let model = StartConversationViewModel(
            lookup: FixedLookupMock(result: .failure(error)), tokens: FakeAccessTokens())
        model.handle = "alice@example.com"
        await model.resolve()
        return model.state
    }

    // MARK: - In-flight .lookingUp transition

    /// Verifies that `state == .lookingUp` is set before the lookup completes.
    ///
    /// Strategy: `PausingLookupMock` suspends indefinitely until `resume()` is called.
    /// Two yields give the model task time to set `.lookingUp`, get the token, and suspend
    /// at `lookup.lookup()`. After confirming `.lookingUp`, we release the mock and let the
    /// task finish.
    @Test func setsLookingUpDuringLookup() async {
        let recipient = ResolvedRecipient(sub: "user-abc", deviceId: 1)
        let mock = PausingLookupMock(returning: recipient)
        let model = StartConversationViewModel(lookup: mock, tokens: FakeAccessTokens())
        model.handle = "alice@example.com"

        #expect(model.state == .idle)

        let task = Task { @MainActor in await model.resolve() }

        // First yield: model task starts, sets .lookingUp, asks for a (fast) token.
        await Task.yield()
        // Second yield: ensures the token's continuation has been processed so the
        // model reaches lookup.lookup() and is now suspended there.
        await Task.yield()

        #expect(model.state == .lookingUp)

        mock.resume()
        await task.value

        #expect(model.state == .ready(recipient))
    }

    /// Verifies that the token is forwarded to the lookup client.
    @Test func currentToken_isPassedToLookup() async throws {
        let recipient = ResolvedRecipient(sub: "user-abc", deviceId: 1)
        let mock = CapturingLookupMock(result: .success(recipient))
        let model = StartConversationViewModel(lookup: mock, tokens: FakeAccessTokens("my-token"))
        model.handle = "alice@example.com"

        await model.resolve()

        #expect(mock.capturedTokens == ["my-token"])
    }
}

// MARK: - Mock helpers

/// Returns a fixed result immediately (no suspension).
private final class FixedLookupMock: UserLookupClient, @unchecked Sendable {
    private let result: Result<ResolvedRecipient, Error>

    init(result: Result<ResolvedRecipient, Error>) {
        self.result = result
    }

    func lookup(handle: String, accessToken: String) async throws -> ResolvedRecipient {
        try result.get()
    }
}

/// Suspends `lookup` indefinitely until `resume()` is called, allowing mid-flight
/// state inspection from the `@MainActor` test.
private final class PausingLookupMock: UserLookupClient, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ResolvedRecipient, Error>?
    /// Set when `resume()` is called before `lookup` has stored its continuation, so the pending
    /// resume is honoured the instant the continuation arrives. Without this, an early `resume()`
    /// is lost and `lookup` suspends forever (deadlock).
    private var resumePending = false
    private let returnValue: ResolvedRecipient

    init(returning returnValue: ResolvedRecipient) {
        self.returnValue = returnValue
    }

    func lookup(handle: String, accessToken: String) async throws -> ResolvedRecipient {
        try await withCheckedThrowingContinuation { cont in
            let resumeNow = lock.withLock { () -> Bool in
                if resumePending {
                    resumePending = false
                    return true
                }
                continuation = cont
                return false
            }
            if resumeNow { cont.resume(returning: returnValue) }
        }
    }

    /// Releases the suspended `lookup` call so it returns the configured value. Safe to call
    /// before `lookup` suspends: the resume is latched and applied when the continuation arrives.
    func resume() {
        let cont = lock.withLock { () -> CheckedContinuation<ResolvedRecipient, Error>? in
            if let stored = continuation {
                continuation = nil
                return stored
            }
            resumePending = true
            return nil
        }
        cont?.resume(returning: returnValue)
    }
}

/// Records the access tokens passed to `lookup`, in order.
private final class CapturingLookupMock: UserLookupClient, @unchecked Sendable {
    private let result: Result<ResolvedRecipient, Error>
    private(set) var capturedTokens: [String] = []

    init(result: Result<ResolvedRecipient, Error>) {
        self.result = result
    }

    func lookup(handle: String, accessToken: String) async throws -> ResolvedRecipient {
        capturedTokens.append(accessToken)
        return try result.get()
    }
}
