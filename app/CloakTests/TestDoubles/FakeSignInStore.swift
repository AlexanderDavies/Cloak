import os
import Security
@testable import Cloak

/// An in-memory ``SignInStore`` whose loads, saves and deletes can be made to fail as a refusing Keychain does.
final class FakeSignInStore: SignInStore {
    private struct State {
        var saved: AuthTokens?
        var loadsFail = false
        var savesFail = false
        var deletesFail = false
        var deletes = 0
        var deleteWaiter: CheckedContinuation<Void, Never>?
    }

    private let state: OSAllocatedUnfairLock<State>

    init(saved: AuthTokens? = nil) {
        state = OSAllocatedUnfairLock(initialState: State(saved: saved))
    }

    var saved: AuthTokens? { state.withLock { $0.saved } }

    /// How often `delete` was called.
    var deletes: Int { state.withLock { $0.deletes } }

    func failLoads() { state.withLock { $0.loadsFail = true } }
    func failSaves() { state.withLock { $0.savesFail = true } }
    func failDeletes() { state.withLock { $0.deletesFail = true } }

    func load() throws -> AuthTokens? {
        try state.withLock {
            guard !$0.loadsFail else { throw KeychainSecret.KeychainError.status(errSecInteractionNotAllowed) }
            return $0.saved
        }
    }

    /// Returns once `delete` has been called.
    func waitForDelete() async {
        await withCheckedContinuation { continuation in
            let isDeleted = state.withLock { state -> Bool in
                if state.deletes == 0 { state.deleteWaiter = continuation }
                return state.deletes > 0
            }
            if isDeleted { continuation.resume() }
        }
    }

    func save(_ tokens: AuthTokens) throws {
        try state.withLock {
            guard !$0.savesFail else { throw KeychainSecret.KeychainError.status(errSecInteractionNotAllowed) }
            $0.saved = tokens
        }
    }

    func delete() throws {
        defer {
            state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.deletes += 1
                defer { state.deleteWaiter = nil }
                return state.deleteWaiter
            }?.resume()
        }
        try state.withLock {
            guard !$0.deletesFail else { throw KeychainSecret.KeychainError.status(errSecInteractionNotAllowed) }
            $0.saved = nil
        }
    }
}
