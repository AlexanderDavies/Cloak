import Foundation
import Testing
@testable import Cloak

/// The system prompt itself makes the app inactive, and can end before or after the app is active again or be
/// interrupted by the app going to the background.
@Suite(.timeLimit(.minutes(1))) @MainActor struct AppLockPromptTests: AppLockScenario {
    let clock = HandClock()
    let authenticator = FakeDeviceAuthenticator()

    /// The app becomes active again while the prompt is still up, then the prompt ends.
    @Test(arguments: [true, false])
    func promptMakingTheAppInactive_doesNotRelockOrPromptAgain(confirmed: Bool) async {
        let lock = await makeOpenLock()
        authenticator.answer = nil
        leave(lock, for: .seconds(60))
        let prompting = Task { await lock.didActivate() }
        await authenticator.waitForPrompts(1)

        lock.willDeactivate()
        await lock.didActivate()
        #expect(lock.isLocked)
        #expect(lock.isCovered)
        authenticator.finish(prompt: 1, confirmed: confirmed)
        await prompting.value

        #expect(lock.isLocked == !confirmed)
        #expect(lock.isCovered == !confirmed)
        #expect(authenticator.prompts == 1)
    }

    /// The prompt ends first, while the app is still inactive behind it.
    @Test(arguments: [true, false])
    func promptEndingWhileInactive_waitsForTheAppToBeActive(confirmed: Bool) async {
        let lock = await makeOpenLock()
        authenticator.answer = nil
        leave(lock, for: .seconds(60))
        let prompting = Task { await lock.didActivate() }
        await authenticator.waitForPrompts(1)

        lock.willDeactivate()
        authenticator.finish(prompt: 1, confirmed: confirmed)
        await prompting.value
        #expect(lock.isLocked == !confirmed)
        #expect(lock.isCovered)
        await lock.didActivate()

        #expect(lock.isCovered == !confirmed)
        #expect(authenticator.prompts == 1)
    }

    /// iOS cancels the prompt when the app goes to the background; a quick return leaves it to the Unlock button.
    @Test func backgroundedWhilePrompting_shortReturn_staysLockedWithoutPromptingAgain() async {
        let lock = await makeOpenLock()
        authenticator.answer = nil
        leave(lock, for: .seconds(60))
        let prompting = Task { await lock.didActivate() }
        await authenticator.waitForPrompts(1)

        leave(lock, for: .seconds(10))
        authenticator.finish(prompt: 1, confirmed: false)
        await prompting.value
        await lock.didActivate()

        #expect(lock.isLocked)
        #expect(authenticator.prompts == 1)
    }

    @Test func confirmedWhileInTheBackground_longReturn_locksAgain() async {
        let lock = await makeOpenLock()
        authenticator.answer = nil
        leave(lock, for: .seconds(60))
        let prompting = Task { await lock.didActivate() }
        await authenticator.waitForPrompts(1)

        lock.willDeactivate()
        lock.didEnterBackground()
        authenticator.finish(prompt: 1, confirmed: true)
        await prompting.value
        clock.advance(by: .seconds(60))
        authenticator.answer = false
        await lock.didActivate()

        #expect(lock.isLocked)
        #expect(authenticator.prompts == 2)
    }

    @Test func lateConfirmation_fromAnEarlierLock_doesNotUnlock() async {
        let lock = await makeOpenLock()
        authenticator.answer = nil
        leave(lock, for: .seconds(60))
        let first = Task { await lock.didActivate() }
        await authenticator.waitForPrompts(1)
        leave(lock, for: .seconds(60))
        let second = Task { await lock.didActivate() }
        await authenticator.waitForPrompts(2)

        authenticator.finish(prompt: 1, confirmed: true)
        await first.value
        #expect(lock.isLocked)

        // The earlier prompt ending must not make the newer one look finished either.
        await lock.unlock()
        #expect(authenticator.prompts == 2)

        authenticator.finish(prompt: 2, confirmed: true)
        await second.value
        #expect(!lock.isLocked)
    }

    @Test func secondUnlockTap_whilePrompting_isIgnored() async {
        let lock = await makeOpenLock()
        authenticator.answer = false
        leave(lock, for: .seconds(60))
        await lock.didActivate()
        authenticator.answer = nil

        let tap = Task { await lock.unlock() }
        await authenticator.waitForPrompts(2)
        await lock.unlock()

        #expect(authenticator.prompts == 2)
        authenticator.finish(prompt: 2, confirmed: true)
        await tap.value
        #expect(!lock.isLocked)
    }
}
