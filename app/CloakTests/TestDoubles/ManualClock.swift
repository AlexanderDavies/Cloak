import Foundation
import os

/// A clock that stands still until a test moves it. Whoever sleeps on it wakes once it reaches their time.
final class ManualClock: Clock {
    struct Instant: InstantProtocol {
        let offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Sleeper {
        let deadline: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = Instant(offset: .zero)
        var sleepers: [UUID: Sleeper] = [:]
        var onNextCancel: (@MainActor @Sendable () -> Void)?
    }

    /// Every sleep that has begun, whether it is over or not.
    @MainActor let sleeps = EventCount()
    let minimumResolution = Duration.zero
    private let state = OSAllocatedUnfairLock(initialState: State())

    var now: Instant { state.withLock { $0.now } }
    /// How many are asleep now.
    var sleeping: Int { state.withLock { $0.sleepers.count } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isOver = state.withLock { state in
                    guard deadline > state.now else { return true }
                    state.sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
                    return false
                }
                if isOver { continuation.resume() }
                // Cancelled before the sleeper was there to be woken.
                if Task.isCancelled { cancel(id) }
                Task { @MainActor in sleeps.record() }
            }
        } onCancel: {
            cancel(id)
        }
    }

    func advance(by duration: Duration) {
        let woken = state.withLock { state in
            state.now = state.now.advanced(by: duration)
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            due.keys.forEach { state.sleepers[$0] = nil }
            return due.values.sorted { $0.deadline < $1.deadline }
        }
        woken.forEach { $0.continuation.resume() }
    }

    /// Runs `action` when somebody's sleep is cancelled next, before whoever cancels it goes on. They must be on the
    /// main actor. It lets a test act in the middle of code that never suspends there.
    func onNextCancel(_ action: @escaping @MainActor @Sendable () -> Void) {
        state.withLock { $0.onNextCancel = action }
    }

    private func cancel(_ id: UUID) {
        let (sleeper, action) = state.withLock { state -> (Sleeper?, (@MainActor @Sendable () -> Void)?) in
            guard let sleeper = state.sleepers.removeValue(forKey: id) else { return (nil, nil) }
            defer { state.onNextCancel = nil }
            return (sleeper, state.onNextCancel)
        }
        sleeper?.continuation.resume(throwing: CancellationError())
        if let action { MainActor.assumeIsolated { action() } }
    }
}
