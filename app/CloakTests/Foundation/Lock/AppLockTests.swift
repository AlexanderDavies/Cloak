import Foundation
import Testing
@testable import Cloak

@Suite(.timeLimit(.minutes(1))) @MainActor struct AppLockTests: AppLockScenario {
    let clock = HandClock()
    let authenticator = FakeDeviceAuthenticator()

    // MARK: - Locking

    @Test("spec:app-lock/long-absence-locks")
    func return_after60Seconds_locks() async {
        let lock = await makeOpenLock()
        authenticator.answer = false

        leave(lock, for: .seconds(60))
        await activate(lock)

        #expect(lock.isLocked)
        #expect(authenticator.reasons == ["Unlock Cloak to read your messages."])
    }

    @Test("spec:app-lock/short-absence-does-not-lock")
    func return_after59Seconds_staysUnlocked() async {
        let lock = await makeOpenLock()

        leave(lock, for: .seconds(59))
        await activate(lock)

        #expect(!lock.isLocked)
        #expect(!lock.isCovered)
        #expect(authenticator.prompts == 0)
    }

    /// `AppLock` takes no `Date`, so the phone's date cannot reach it: only the monotonic instant moves here.
    @Test("spec:app-lock/changing-the-phone-s-clock-does-not-skip-the-lock")
    func wallClockMovedBack_stillLocks() async {
        let lock = await makeOpenLock()
        authenticator.answer = false

        leave(lock, for: .seconds(60))
        await activate(lock)

        #expect(lock.isLocked)
    }

    @Test func defaultClock_isTheContinuousClock_soAShortReturnStaysUnlocked() async {
        let lock = AppLock(authenticator: authenticator)
        lock.isSignedIn = true

        lock.didEnterBackground()
        await activate(lock)

        #expect(!lock.isLocked)
    }

    @Test func twoShortAbsences_areNotAddedUp() async {
        let lock = await makeOpenLock()

        leave(lock, for: .seconds(40))
        await activate(lock)
        leave(lock, for: .seconds(40))
        await activate(lock)

        #expect(!lock.isLocked)
    }

    /// iOS can bring the app forward and send it back without it ever becoming active.
    @Test func backgroundedAgain_withoutBecomingActive_countsFromTheFirstTime() async {
        let lock = await makeOpenLock()
        authenticator.answer = false

        leave(lock, for: .seconds(40))
        lock.didEnterBackground()
        clock.advance(by: .seconds(20))
        await activate(lock)

        #expect(lock.isLocked)
    }

    @Test func inactiveOnly_neverLocks() async {
        let lock = await makeOpenLock()

        lock.willDeactivate()
        clock.advance(by: .seconds(300))
        await activate(lock)

        #expect(!lock.isLocked)
        #expect(!lock.isCovered)
    }

    @Test func signedOut_neverLocks() async {
        let lock = makeLock()

        lock.lockAtLaunch()
        await activate(lock)
        leave(lock, for: .seconds(300))
        await activate(lock)

        #expect(!lock.isLocked)
        #expect(authenticator.prompts == 0)
    }

    @Test func launch_locksBeforeTheAppIsActive_thenPromptsOnce() async {
        let lock = makeLock()
        lock.isSignedIn = true

        lock.lockAtLaunch()

        #expect(lock.isLocked)
        #expect(authenticator.prompts == 0)
        await activate(lock)
        #expect(!lock.isLocked)
        #expect(authenticator.prompts == 1)
    }

    // MARK: - Unlocking

    @Test("spec:app-lock/confirmed-owner-unlocks")
    func confirmedOwner_unlocks() async {
        let lock = await makeOpenLock()

        leave(lock, for: .seconds(60))
        await activate(lock)

        #expect(!lock.isLocked)
        #expect(!lock.isCovered)
        #expect(authenticator.prompts == 1)
    }

    @Test("spec:app-lock/failed-or-cancelled-prompt-stays-locked")
    func failedPrompt_staysLocked_withoutPromptingAgain() async {
        let lock = await makeOpenLock()
        authenticator.answer = false
        leave(lock, for: .seconds(60))

        await activate(lock)
        lock.willDeactivate()
        await activate(lock)

        #expect(lock.isLocked)
        #expect(authenticator.prompts == 1)

        authenticator.answer = true
        await lock.unlock()

        #expect(!lock.isLocked)
        #expect(authenticator.prompts == 2)
    }

    @Test func unlock_whenNotLocked_doesNotPrompt() async {
        let lock = await makeOpenLock()

        await lock.unlock()

        #expect(authenticator.prompts == 0)
    }

    // MARK: - Covering

    @Test func beforeTheFirstActivation_isCovered() {
        #expect(makeLock().isCovered)
    }

    @Test("spec:app-lock/leaving-the-app-covers-it-at-once")
    func willDeactivate_coversSynchronously() async {
        let lock = await makeOpenLock()

        lock.willDeactivate()

        #expect(lock.isCovered)
        #expect(!lock.isLocked)
    }

    @Test func didEnterBackground_withoutWillDeactivate_covers() async {
        let lock = await makeOpenLock()

        lock.didEnterBackground()

        #expect(lock.isCovered)
    }

    @Test func didActivate_whenUnlocked_uncovers() async {
        let lock = await makeOpenLock()
        lock.willDeactivate()

        await activate(lock)

        #expect(!lock.isCovered)
    }

    @Test func locked_staysCovered_whenActive() async {
        let lock = await makeOpenLock()
        authenticator.answer = false
        leave(lock, for: .seconds(60))

        await activate(lock)

        #expect(lock.isCovered)
    }

    /// Nothing may see the app uncovered between a long absence and its lock.
    @Test func longReturn_isNeverUncoveredBeforeTheLock() async {
        let lock = await makeOpenLock()
        authenticator.answer = nil
        leave(lock, for: .seconds(60))

        let prompting = Task { await activate(lock) }
        await authenticator.waitForPrompts(1)

        #expect(lock.isCovered)
        #expect(lock.isLocked)
        authenticator.finish(prompt: 1, confirmed: true)
        await prompting.value
    }

    // MARK: - iPhone without a passcode

    @Test func noPasscode_whenDue_staysUnlocked_andReportsUnprotected() async {
        let lock = await makeOpenLock()
        var reports = 0
        lock.onUnprotected = { reports += 1 }
        authenticator.hasPasscode = false

        leave(lock, for: .seconds(60))
        await activate(lock)

        #expect(!lock.isLocked)
        #expect(!lock.isCovered)
        #expect(reports == 1)
        #expect(authenticator.prompts == 0)
    }

    @Test func noPasscode_shortAbsence_reportsNothing() async {
        let lock = await makeOpenLock()
        var reports = 0
        lock.onUnprotected = { reports += 1 }
        authenticator.hasPasscode = false

        leave(lock, for: .seconds(59))
        await activate(lock)

        #expect(reports == 0)
    }

    @Test func noPasscode_atLaunch_staysUnlocked_andReportsUnprotected() {
        let lock = makeLock()
        lock.isSignedIn = true
        var reports = 0
        lock.onUnprotected = { reports += 1 }
        authenticator.hasPasscode = false

        lock.lockAtLaunch()

        #expect(!lock.isLocked)
        #expect(reports == 1)
    }

    /// Removing the passcode needs the passcode, and a lock nobody can open would shut the owner out.
    @Test func passcodeRemovedWhileLocked_unlock_opensAndReportsUnprotected() async {
        let lock = await makeOpenLock()
        var reports = 0
        lock.onUnprotected = { reports += 1 }
        authenticator.answer = false
        leave(lock, for: .seconds(60))
        await activate(lock)

        authenticator.hasPasscode = false
        await lock.unlock()

        #expect(!lock.isLocked)
        #expect(reports == 1)
        #expect(authenticator.prompts == 1)
    }

    @Test func faceIDReason_isInTheBundle() {
        let reason = Bundle.main.object(forInfoDictionaryKey: "NSFaceIDUsageDescription") as? String

        #expect(reason == "Unlock Cloak to read your messages.")
        #expect(reason == String(localized: AppLock.unlockReason))
    }
}
