import Foundation
import os
@testable import Cloak

/// Owes nothing; says whether earlier history is still unconfirmed, or fails to.
final class FakeHistoryConfirmations: ConfirmationStore {
    private struct Failure: Error {}
    private struct State {
        var hasUnconfirmedHistory = false
        var fails = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    init(hasUnconfirmedHistory: Bool = false) {
        setHasUnconfirmedHistory(hasUnconfirmedHistory)
    }

    func setHasUnconfirmedHistory(_ value: Bool) { state.withLock { $0.hasUnconfirmedHistory = value } }
    func failReads() { state.withLock { $0.fails = true } }

    func pending(limit: Int) throws -> [PendingConfirmation] { [] }
    func remove(_ confirmations: [PendingConfirmation]) throws {}
    func stillOwes(_ confirmations: [PendingConfirmation]) throws -> Bool { true }

    func hasUnconfirmedHistory() throws -> Bool {
        try state.withLock { state in
            if state.fails { throw Failure() }
            return state.hasUnconfirmedHistory
        }
    }
}
