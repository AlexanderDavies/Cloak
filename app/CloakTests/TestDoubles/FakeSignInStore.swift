import os
import Security
@testable import Cloak

/// An in-memory ``SignInStore`` whose saves and deletes can be made to fail as a refusing Keychain does.
final class FakeSignInStore: SignInStore {
    private struct State {
        var saved: AuthTokens?
        var savesFail = false
        var deletesFail = false
    }

    private let state: OSAllocatedUnfairLock<State>

    init(saved: AuthTokens? = nil) {
        state = OSAllocatedUnfairLock(initialState: State(saved: saved))
    }

    var saved: AuthTokens? { state.withLock { $0.saved } }

    func failSaves() { state.withLock { $0.savesFail = true } }
    func failDeletes() { state.withLock { $0.deletesFail = true } }

    func load() throws -> AuthTokens? { saved }

    func save(_ tokens: AuthTokens) throws {
        try state.withLock {
            guard !$0.savesFail else { throw KeychainSecret.KeychainError.status(errSecInteractionNotAllowed) }
            $0.saved = tokens
        }
    }

    func delete() throws {
        try state.withLock {
            guard !$0.deletesFail else { throw KeychainSecret.KeychainError.status(errSecInteractionNotAllowed) }
            $0.saved = nil
        }
    }
}
