import Foundation
import Testing
@testable import Cloak

/// A scheduler whose results are counted, so that a test can wait for one.
@MainActor
private final class Scenario {
    let scheduler: SyncScheduler
    let sync: GatedSync
    let synced = EventCount()
    private(set) var outcomes: [BacklogSyncOutcome] = []

    init(_ outcomes: [BacklogSyncOutcome], gated: Bool, clock: ManualClock) {
        sync = GatedSync(outcomes, gated: gated)
        scheduler = SyncScheduler(sync: sync, clock: clock, backoff: Backoff(jitter: { 1 }))
        scheduler.onSynced = { [weak self] result in
            self?.outcomes.append(result.outcome)
            self?.synced.record()
        }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SyncSchedulerTests {
    private let clock = ManualClock()

    private func scenario(_ outcomes: [BacklogSyncOutcome] = [], gated: Bool = false) -> Scenario {
        Scenario(outcomes, gated: gated, clock: clock)
    }

    /// Open, with both fetches that follow done, so that only what a test causes is waiting. `then` are the outcomes
    /// of the fetches after those two. One sleep has begun.
    private func settled(then outcomes: [BacklogSyncOutcome]) async -> Scenario {
        let test = scenario([.completed, .completed] + outcomes)
        test.scheduler.connectionChanged(isOpen: true)
        await test.synced.wait(for: 1)
        await clock.sleeps.wait(for: 1)
        clock.advance(by: .seconds(4))
        await test.synced.wait(for: 2)
        return test
    }

    /// Checks that the next fetch comes after `delay` and no sooner, and waits for its result.
    private func expectFetch(_ test: Scenario, after delay: Duration, number: Int) async {
        let asleep = clock.sleeping
        clock.advance(by: delay - .milliseconds(1))
        #expect(clock.sleeping == asleep)
        clock.advance(by: .milliseconds(1))
        await test.synced.wait(for: number)
    }

    /// The timer's task takes a turn after it wakes; the suite's time limit ends a wait for one that never does.
    private func waitUntilFailingLong(_ scheduler: SyncScheduler) async {
        while !scheduler.hasBeenFailingLong, !Task.isCancelled { await Task.yield() }
    }

    // MARK: - Fetching

    @Test("spec:message-history/reconnecting-fetches-missed-messages")
    func connected_syncs_andAgainAfterTheSettleWindow() async {
        let test = scenario()

        test.scheduler.connectionChanged(isOpen: true)
        await test.synced.wait(for: 1)
        await clock.sleeps.wait(for: 1)
        await expectFetch(test, after: .seconds(4), number: 2)

        #expect(test.outcomes == [.completed, .completed])
        #expect(clock.sleeping == 0)

        test.scheduler.connectionChanged(isOpen: false)
        test.scheduler.connectionChanged(isOpen: true)
        await test.synced.wait(for: 3)
    }

    @Test func toldItIsOpenTwice_fetchesOnce() async {
        let test = scenario(gated: true)

        test.scheduler.connectionChanged(isOpen: true)
        await test.sync.started.wait(for: 1)
        let run = test.scheduler.run
        test.scheduler.connectionChanged(isOpen: true)
        test.sync.release()
        await run?.value

        #expect(test.sync.started.count == 1)
        #expect(test.scheduler.run == nil)
    }

    @Test func syncNow_joinsARunningFetch() async {
        let test = scenario(gated: true)
        var returned = 0
        let first = Task {
            await test.scheduler.syncNow()
            returned += 1
        }
        let second = Task {
            await test.scheduler.syncNow()
            returned += 1
        }
        await test.sync.started.wait(for: 1)
        #expect(returned == 0)

        test.sync.release()
        await first.value
        await second.value

        #expect(test.sync.started.count == 1)
        #expect(test.synced.count == 1)
    }

    /// The running one may have read the server before the settle window passed.
    @Test func settleWindowEndsDuringAFetch_anotherFollowsIt() async {
        let test = scenario(gated: true)
        test.scheduler.connectionChanged(isOpen: true)
        await test.sync.started.wait(for: 1)
        await clock.sleeps.wait(for: 1)

        clock.advance(by: .seconds(4))
        test.sync.release()
        await test.sync.started.wait(for: 2)
        test.sync.release()
        await test.synced.wait(for: 2)

        #expect(test.sync.mostAtOnce == 1)
    }

    // MARK: - Repeating

    @Test("spec:message-history/failed-fetch-is-repeated")
    func failedSync_isRepeatedWithBackoff() async {
        let test = await settled(then: [.unreachable, .unreachable, .unreachable, .completed, .unreachable])

        await test.scheduler.syncNow()
        #expect(test.scheduler.isFailing)
        await clock.sleeps.wait(for: 3)  // The repeat and the 3 seconds until it shows.
        await expectFetch(test, after: .seconds(1), number: 4)
        await clock.sleeps.wait(for: 4)
        #expect(!test.scheduler.hasBeenFailingLong)
        clock.advance(by: .seconds(2))
        await test.synced.wait(for: 5)
        await waitUntilFailingLong(test.scheduler)
        await clock.sleeps.wait(for: 5)
        await expectFetch(test, after: .seconds(4), number: 6)

        #expect(!test.scheduler.isFailing)
        #expect(!test.scheduler.hasBeenFailingLong)
        #expect(clock.sleeping == 0)

        // Success starts the backoff again.
        await test.scheduler.syncNow()
        await clock.sleeps.wait(for: 7)
        await expectFetch(test, after: .seconds(1), number: 8)
    }

    @Test func blocked_isRepeated() async {
        let test = await settled(then: [.blocked, .blocked])

        await test.scheduler.syncNow()
        #expect(test.scheduler.isBlocked)
        #expect(!test.scheduler.isFailing)
        await clock.sleeps.wait(for: 2)
        await expectFetch(test, after: .seconds(1), number: 4)
        await clock.sleeps.wait(for: 3)
        await expectFetch(test, after: .seconds(2), number: 5)

        #expect(!test.scheduler.isBlocked)
        #expect(clock.sleeping == 0)
    }

    /// A fetch that does not reach the server says nothing about the store.
    @Test(arguments: [false, true])
    func unreachableAfterAStoreFailure_staysBlockedUntilAFetchCompletes(liveMessage: Bool) async {
        let outcomes: [BacklogSyncOutcome] = [.unreachable, .completed]
        let test = await settled(then: liveMessage ? outcomes : [.blocked] + outcomes)
        if liveMessage {
            test.scheduler.storeFailed()
        } else {
            await test.scheduler.syncNow()
        }

        await test.scheduler.syncNow()
        #expect(test.scheduler.isFailing)
        #expect(test.scheduler.isBlocked)

        await test.scheduler.syncNow()
        #expect(!test.scheduler.isBlocked)
    }

    /// A live message is withheld from the backlog for the settle window, so an earlier repeat cannot bring it back.
    @Test func storeFailed_isFetchedWithBackoff_andAgainAfterTheSettleWindow() async {
        let test = await settled(then: [])

        test.scheduler.storeFailed()
        #expect(test.scheduler.isBlocked)
        #expect(test.scheduler.run == nil)
        await clock.sleeps.wait(for: 3)
        await expectFetch(test, after: .seconds(1), number: 3)
        #expect(!test.scheduler.isBlocked)
        await expectFetch(test, after: .seconds(3), number: 4)

        #expect(clock.sleeping == 0)
    }

    @Test func storeFailedWhileClosed_isFetchedOnOpening() async {
        let test = scenario()

        test.scheduler.storeFailed()

        #expect(test.scheduler.isBlocked)
        #expect(test.scheduler.nextRepeat == nil)
        test.scheduler.connectionChanged(isOpen: true)
        await test.synced.wait(for: 1)
        #expect(!test.scheduler.isBlocked)
    }

    @Test func closed_stopsRepeating() async {
        let test = await settled(then: [.unreachable])
        await test.scheduler.syncNow()
        await clock.sleeps.wait(for: 3)

        test.scheduler.connectionChanged(isOpen: false)

        #expect(clock.sleeping == 0)
        #expect(test.scheduler.nextRepeat == nil)
        clock.advance(by: .seconds(60))
        #expect(test.sync.started.count == 3)
        #expect(!test.scheduler.hasBeenFailingLong)
    }

    @Test func fetchFailsAfterClosing_isReportedButNotRepeated() async {
        let test = scenario([.unreachable], gated: true)
        test.scheduler.connectionChanged(isOpen: true)
        await test.sync.started.wait(for: 1)
        await clock.sleeps.wait(for: 1)
        let run = test.scheduler.run

        test.scheduler.connectionChanged(isOpen: false)
        test.sync.release()
        await run?.value

        #expect(test.outcomes == [.unreachable])
        #expect(test.scheduler.nextRepeat == nil)
        #expect(clock.sleeping == 0)
    }

    // MARK: - Failing for long

    @Test func failingFor3Seconds_isLong_untilTheConnectionCloses() async {
        // The repeat due at the 3 seconds fails too, or its success would end the long failure at once.
        let test = await settled(then: [.unreachable, .unreachable, .unreachable])
        await test.scheduler.syncNow()
        await clock.sleeps.wait(for: 3)
        await expectFetch(test, after: .seconds(1), number: 4)
        await clock.sleeps.wait(for: 4)

        clock.advance(by: .milliseconds(1_999))
        #expect(clock.sleeping == 2)
        #expect(!test.scheduler.hasBeenFailingLong)
        clock.advance(by: .milliseconds(1))
        await waitUntilFailingLong(test.scheduler)
        #expect(test.scheduler.hasBeenFailingLong)

        test.scheduler.connectionChanged(isOpen: false)
        #expect(!test.scheduler.hasBeenFailingLong)
    }

    @Test(arguments: [BacklogSyncOutcome.completed, .blocked])
    func longFailure_endsWhenTheServerIsReached(outcome: BacklogSyncOutcome) async {
        let test = await settled(then: [.unreachable, outcome])
        await test.scheduler.syncNow()
        await clock.sleeps.wait(for: 3)
        clock.advance(by: .milliseconds(999))
        await test.scheduler.syncNow()

        // The 3 seconds are not counted any more: all that can be left asleep is the repeat.
        #expect(clock.sleeping == (outcome == .completed ? 0 : 1))
        #expect(!test.scheduler.hasBeenFailingLong)
    }

    // MARK: - The end

    @Test func end_duringAFetch_reportsAndRepeatsNothing() async {
        let test = scenario([.unreachable], gated: true)
        test.scheduler.connectionChanged(isOpen: true)
        await test.sync.started.wait(for: 1)
        await clock.sleeps.wait(for: 1)
        let run = test.scheduler.run

        test.scheduler.end()
        test.sync.release()
        await run?.value

        #expect(test.outcomes.isEmpty)
        #expect(!test.scheduler.isFailing)
        #expect(test.scheduler.nextRepeat == nil)
        #expect(clock.sleeping == 0)
    }

    @Test func end_beforeTheFetchBegan_fetchesNothing() async {
        let test = scenario()
        test.scheduler.connectionChanged(isOpen: true)
        let run = test.scheduler.run

        test.scheduler.end()
        await run?.value

        #expect(test.sync.started.isEmpty)
    }

    @Test func afterEnd_nothingIsFetched() async {
        let test = await settled(then: [])
        test.scheduler.end()

        test.scheduler.connectionChanged(isOpen: false)
        test.scheduler.connectionChanged(isOpen: true)
        test.scheduler.storeFailed()
        await test.scheduler.syncNow()

        #expect(test.scheduler.run == nil)
        #expect(test.scheduler.nextRepeat == nil)
        #expect(test.sync.started.count == 2)
    }

    @Test func end_cancelsARepeatThatIsDue() async {
        let test = await settled(then: [.unreachable])
        await test.scheduler.syncNow()
        await clock.sleeps.wait(for: 3)

        test.scheduler.end()

        #expect(clock.sleeping == 0)
    }
}

// MARK: - The settle fetch behind a running one

extension SyncSchedulerTests {
    /// Open, with the first fetch still running and the settle window over.
    private func settleFetchWaiting() async -> Scenario {
        let test = scenario(gated: true)
        test.scheduler.connectionChanged(isOpen: true)
        await test.sync.started.wait(for: 1)
        await clock.sleeps.wait(for: 1)
        clock.advance(by: .seconds(4))
        while !test.scheduler.isSettleFetchWaiting, !Task.isCancelled { await Task.yield() }
        return test
    }

    /// Lets the running fetch end, and returns once the settle fetch behind it has decided what to do.
    private func endRunningFetch(_ test: Scenario) async {
        test.sync.release()
        while test.scheduler.isSettleFetchWaiting, !Task.isCancelled { await Task.yield() }
    }

    @Test func closedWhileTheSettleFetchWaits_nothingFollows() async {
        let test = await settleFetchWaiting()

        test.scheduler.connectionChanged(isOpen: false)
        await endRunningFetch(test)

        #expect(test.scheduler.run == nil)
        #expect(test.sync.started.count == 1)
    }

    /// Reopening has its own settle fetch, a whole window later.
    @Test func reopenedWhileTheSettleFetchWaits_onlyTheNewOneFollows() async {
        let test = await settleFetchWaiting()

        test.scheduler.connectionChanged(isOpen: false)
        test.scheduler.connectionChanged(isOpen: true)
        await endRunningFetch(test)

        #expect(test.scheduler.run == nil)
        await clock.sleeps.wait(for: 2)
        clock.advance(by: .seconds(4))
        await test.sync.started.wait(for: 2)
        test.sync.release()
        await test.synced.wait(for: 2)
    }
}
