import Foundation
import os
@testable import Cloak

/// Records each time a sync takes; fails when told to.
final class FakeExpiryStore: ExpiryStore {
    struct Note: Equatable {
        let expiredAt: Date?
        let isBaseline: Bool
    }

    private struct Failure: Error {}
    private struct State {
        var notes: [Note] = []
        var fails = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var notes: [Note] { state.withLock { $0.notes } }
    func failNotes() { state.withLock { $0.fails = true } }

    func note(_ expiredAt: Date?, isBaseline: Bool) throws {
        try state.withLock { state in
            if state.fails { throw Failure() }
            state.notes.append(Note(expiredAt: expiredAt, isBaseline: isBaseline))
        }
    }

    func untold() throws -> Date? { nil }
    func markTold(_ expiredAt: Date) throws {}
}
