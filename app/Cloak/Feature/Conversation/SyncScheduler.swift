import Foundation
import Observation

/// Fetches missed messages without being asked: when the connection opens, again after the server's settle window, and
/// after a failure until a fetch works. One fetch runs at a time.
@MainActor
@Observable
final class SyncScheduler {
    /// The server withholds the newest messages for this long, and a second more.
    private static let settleWindow = Duration.seconds(4)
    private static let longFailure = Duration.seconds(3)

    /// The last fetch could not reach the server.
    private(set) var isFailing = false
    /// Saving failed, in a fetch or for a live message, and no fetch has completed since. One that cannot reach the
    /// server says nothing about the store.
    private(set) var isBlocked = false
    /// Fetching has been failing to reach the server for 3 seconds, while the connection is open.
    private(set) var hasBeenFailingLong = false
    @ObservationIgnored var onSynced: (@MainActor (BacklogSyncResult) -> Void)?

    private let sync: any BacklogSyncing
    private let clock: any Clock<Duration>
    @ObservationIgnored private var backoff: Backoff
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var isEnded = false
    /// The fetch under way. A test awaits it to know that the scheduler is done with it.
    @ObservationIgnored private(set) var run: Task<Void, Never>?
    /// The wait before a failed fetch is made again.
    @ObservationIgnored private(set) var nextRepeat: Task<Void, Never>?
    @ObservationIgnored private var settleFetch: Task<Void, Never>?
    /// Whether the settle fetch is waiting for a running one. A test awaits it, so as to close the connection then.
    @ObservationIgnored private(set) var isSettleFetchWaiting = false
    @ObservationIgnored private var longFailureTimer: Task<Void, Never>?

    init(sync: any BacklogSyncing, clock: any Clock<Duration>, backoff: Backoff) {
        self.sync = sync
        self.clock = clock
        self.backoff = backoff
    }

    /// Fetches when the connection opens; while it is closed nothing is repeated.
    func connectionChanged(isOpen: Bool) {
        guard isOpen != self.isOpen, !isEnded else { return }
        self.isOpen = isOpen
        if isOpen {
            startFetch()
            fetchAfterSettleWindow()
        } else {
            stopWaiting()
        }
    }

    /// Returns when the fetch is done, the one already running if there is one.
    func syncNow() async {
        guard !isEnded else { return }
        await startFetch().value
    }

    /// A live message could not be saved, and the backlog still has it. It is withheld from there for the settle
    /// window, so a repeat before that may succeed without it.
    func storeFailed() {
        guard !isEnded else { return }
        isBlocked = true
        repeatLater()
        if isOpen { fetchAfterSettleWindow() }
    }

    /// For good: nothing is fetched, reported or repeated afterwards.
    func end() {
        isEnded = true
        isOpen = false
        run?.cancel()
        stopWaiting()
    }

    @discardableResult
    private func startFetch() -> Task<Void, Never> {
        if let run { return run }
        let task = Task { await fetch() }
        run = task
        return task
    }

    private func fetch() async {
        // It can be ended before it starts.
        let result = isEnded ? nil : await sync.sync()
        // Cleared first, so that whoever is told of the result can ask for another fetch.
        run = nil
        guard let result, !isEnded else { return }
        take(result.outcome)
        onSynced?(result)
    }

    private func take(_ outcome: BacklogSyncOutcome) {
        isFailing = outcome == .unreachable
        switch outcome {
        case .completed:
            isBlocked = false
            backoff.reset()
            nextRepeat?.cancel()
            nextRepeat = nil
            endLongFailure()
        case .unreachable:
            startLongFailureTimer()
            repeatLater()
        case .blocked:
            isBlocked = true
            endLongFailure()
            repeatLater()
        }
    }

    /// Does nothing while a repeat is already due.
    private func repeatLater() {
        guard isOpen, nextRepeat == nil else { return }
        let delay = backoff.next()
        nextRepeat = Task {
            guard await waited(delay) else { return }
            nextRepeat = nil
            await syncNow()
        }
    }

    private func fetchAfterSettleWindow() {
        settleFetch?.cancel()
        settleFetch = Task {
            guard await waited(Self.settleWindow) else { return }
            // One already running began too early to see what has settled since.
            if let run {
                isSettleFetchWaiting = true
                await run.value
                isSettleFetchWaiting = false
            }
            guard !Task.isCancelled else { return }
            await syncNow()
        }
    }

    private func startLongFailureTimer() {
        guard isOpen, longFailureTimer == nil else { return }
        longFailureTimer = Task {
            guard await waited(Self.longFailure) else { return }
            hasBeenFailingLong = true
        }
    }

    private func endLongFailure() {
        longFailureTimer?.cancel()
        longFailureTimer = nil
        hasBeenFailingLong = false
    }

    private func stopWaiting() {
        settleFetch?.cancel()
        nextRepeat?.cancel()
        nextRepeat = nil
        endLongFailure()
    }

    /// Whether the time passed, rather than the wait being cancelled.
    private func waited(_ duration: Duration) async -> Bool {
        do {
            try await clock.sleep(for: duration)
        } catch {
            return false
        }
        return !Task.isCancelled
    }
}
