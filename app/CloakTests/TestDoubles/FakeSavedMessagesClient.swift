import Foundation
@testable import Cloak

/// The server's side of confirming: it records every request and answers as told.
@MainActor
final class FakeSavedMessagesClient: SavedMessagesClient {
    /// The ids of each request, in order.
    private(set) var requests: [[String]] = []
    private(set) var deviceIds: Set<UInt32> = []
    let calls = EventCount()
    private var failures: [any Error] = []
    private var isHolding = false
    private var held: CheckedContinuation<Void, Never>?

    func failNext(with error: any Error) { failures.append(error) }

    /// The next request gets no answer until ``answer()``.
    func holdNext() { isHolding = true }

    func answer() {
        held?.resume()
        held = nil
    }

    func confirm(_ messageIds: [String], deviceId: UInt32, accessToken: String) async throws {
        requests.append(messageIds)
        deviceIds.insert(deviceId)
        let failure = failures.isEmpty ? nil : failures.removeFirst()
        if isHolding {
            isHolding = false
            await withCheckedContinuation {
                held = $0
                calls.record()
            }
        } else {
            calls.record()
        }
        if let failure { throw failure }
    }
}

/// The real store, telling a test when the sender has removed rows or found nothing left to send.
final class WatchedConfirmationStore: ConfirmationStore {
    private let store: any ConfirmationStore
    @MainActor let emptied = EventCount()
    /// The error the next check of what is still owed fails with.
    @MainActor var nextCheckFailure: (any Error)?

    init(_ store: any ConfirmationStore) { self.store = store }

    func pending(limit: Int) throws -> [PendingConfirmation] {
        let pending = try store.pending(limit: limit)
        // The sender reads on the main actor.
        if pending.isEmpty { MainActor.assumeIsolated { emptied.record() } }
        return pending
    }

    func remove(_ confirmations: [PendingConfirmation]) throws { try store.remove(confirmations) }

    func stillOwes(_ confirmations: [PendingConfirmation]) throws -> Bool {
        let failure = MainActor.assumeIsolated {
            defer { nextCheckFailure = nil }
            return nextCheckFailure
        }
        if let failure { throw failure }
        return try store.stillOwes(confirmations)
    }

    func hasUnconfirmedHistory() throws -> Bool { try store.hasUnconfirmedHistory() }
}
