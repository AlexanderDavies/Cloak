import Testing
import UIKit
@testable import Cloak

/// An in-memory ``AuthService``: answers each `login` with the next queued result. When `gated`, `login` holds until
/// the test calls ``release()``, so a test can act while a sign-in is in flight without sleeping.
@MainActor
final class FakeAuthService: AuthService {
    private var results: [Result<AuthTokens, any Error>]
    private let gated: Bool
    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?
    private(set) var calls = 0

    init(_ results: [Result<AuthTokens, any Error>], gated: Bool = false) {
        self.results = results
        self.gated = gated
    }

    func login(presenting: UIViewController) async throws -> AuthTokens {
        calls += 1
        if gated {
            // A second login while one is held would leak the first continuation and hang the test: fail instead.
            guard held == nil else {
                Issue.record("FakeAuthService: second login while one is held")
                throw SignInError.failed
            }
            await withCheckedContinuation { continuation in
                held = continuation
                heldWaiter?.resume()
                heldWaiter = nil
            }
        }
        guard !results.isEmpty else {
            Issue.record("FakeAuthService: login called with no result queued")
            throw SignInError.failed
        }
        return try results.removeFirst().get()
    }

    /// Returns once a gated `login` is holding.
    func waitUntilHeld() async {
        guard held == nil else { return }
        await withCheckedContinuation { heldWaiter = $0 }
    }

    /// Lets a held `login` return its result.
    func release() {
        held?.resume()
        held = nil
    }
}
