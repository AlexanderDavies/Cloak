import Foundation
import os
@testable import Cloak

/// Runs the work at once and counts the runs.
actor FakeBackgroundTime: BackgroundTime {
    private(set) var runs = 0

    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        runs += 1
        return try await work()
    }
}

/// Answers `canSave`. ``holdNext()`` makes the next answer wait for ``release()``.
actor FakeSavePermission {
    private var allowed: Bool
    private var holdsNext = false
    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?

    init(_ allowed: Bool = true) {
        self.allowed = allowed
    }

    func set(_ allowed: Bool) { self.allowed = allowed }
    func holdNext() { holdsNext = true }

    func answer() async -> Bool {
        if holdsNext {
            holdsNext = false
            await withCheckedContinuation { continuation in
                held = continuation
                heldWaiter?.resume()
                heldWaiter = nil
            }
        }
        return allowed
    }

    func waitUntilHeld() async {
        guard held == nil else { return }
        await withCheckedContinuation { heldWaiter = $0 }
    }

    func release() {
        held?.resume()
        held = nil
    }
}

/// A clock that stands still, and lets a test wait until it has been read a number of times.
final class FakeClock: Sendable {
    private struct State {
        var reads = 0
        var target = 0
        var waiter: CheckedContinuation<Void, Never>?
    }

    let date = Date(timeIntervalSince1970: 1_800_000_000)
    private let state = OSAllocatedUnfairLock(initialState: State())

    func read() -> Date {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.reads += 1
            guard state.reads >= state.target else { return nil }
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
        return date
    }

    func waitForReads(_ count: Int) async {
        await withCheckedContinuation { continuation in
            let reached = state.withLock { state -> Bool in
                guard state.reads < count else { return true }
                state.target = count
                state.waiter = continuation
                return false
            }
            if reached { continuation.resume() }
        }
    }
}

/// For tests that never compare an ending with the sign-in it names.
extension SignInSession {
    func begin(_ tokens: AuthTokens) async { await begin(tokens, as: UUID()) }
    func restore(_ tokens: AuthTokens) { restore(tokens, as: UUID()) }
}

/// Runs `script` on a session, lets the session go, and returns how many times it signalled an ending. The stream
/// finishes with the session, so silence is counted rather than waited for.
func countEndings(
    of makeSession: @autoclosure () -> SignInSession,
    during script: (SignInSession) async throws -> Void
) async throws -> Int {
    func endings() async throws -> AsyncStream<UUID> {
        let session = makeSession()
        try await script(session)
        return session.endings
    }
    var count = 0
    for await _ in try await endings() { count += 1 }
    return count
}
