import Foundation
import Observation

/// Decides when the app is locked and when its content must be covered. It fails closed: only a confirmed owner, or an
/// iPhone with no passcode, opens it.
@MainActor
@Observable
final class AppLock {
    static let unlockReason: LocalizedStringResource = "Unlock Cloak to read your messages."
    private static let allowedAbsence = Duration.seconds(60)

    private(set) var isLocked = false
    /// Nothing locks while this is `false`, so set it before ``lockAtLaunch()``.
    var isSignedIn = false
    /// The lock was due but the iPhone has no passcode, so the app is open.
    var onUnprotected: () -> Void = {}

    private let authenticator: DeviceAuthenticator
    private let now: () -> ContinuousClock.Instant
    private var isActive = false
    /// When the app went to the background, until it is next active.
    private var leftAt: ContinuousClock.Instant?
    /// Counts the locks, so a prompt's answer opens only the lock it was shown for.
    private var lockNumber = 0
    /// The lock whose prompt is on screen.
    private var promptingLock: Int?
    /// This lock has not shown its one automatic prompt.
    private var owesPrompt = false

    /// - Parameter now: must not follow the phone's date, which the user can change.
    init(authenticator: DeviceAuthenticator, now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.authenticator = authenticator
        self.now = now
    }

    /// True whenever the app is locked or not active.
    var isCovered: Bool { isLocked || !isActive }

    /// For a launch with a saved sign-in, before the app is first active; the prompt follows that activation.
    func lockAtLaunch() {
        guard isSignedIn else { return }
        lock()
    }

    func willDeactivate() {
        isActive = false
    }

    func didEnterBackground() {
        isActive = false
        // iOS can background the app twice with no activation between; the absence began the first time.
        leftAt = leftAt ?? now()
    }

    /// Synchronous, so it cannot take effect after the app has left again.
    func didActivate() {
        // Lock before becoming active, so the content is never uncovered in between.
        if isSignedIn, let leftAt, leftAt.duration(to: now()) >= Self.allowedAbsence {
            lock()
        }
        leftAt = nil
        isActive = true
    }

    /// Shows this lock's one automatic prompt, if it is still owed. Call it after ``didActivate()``. The call can run
    /// after the app has left again; the prompt then stays owed until the next activation.
    func promptIfNeeded() async {
        guard isActive, owesPrompt else { return }
        await unlock()
    }

    /// Prompts for the owner. Ignored while this lock's prompt is already up.
    func unlock() async {
        guard isLocked, promptingLock != lockNumber else { return }
        // The passcode can be removed while the app is locked; without one no prompt could ever succeed.
        guard authenticator.hasPasscode else { return stayOpenUnprotected() }
        owesPrompt = false
        let lock = lockNumber
        promptingLock = lock
        let isOwner = await authenticator.confirmOwner(reason: Self.unlockReason)
        guard lock == lockNumber else { return }
        promptingLock = nil
        if isOwner { isLocked = false }
    }

    /// Starts a new lock even when already locked: a prompt left over from before a long absence opens nothing, and the
    /// user is prompted afresh.
    private func lock() {
        guard authenticator.hasPasscode else { return stayOpenUnprotected() }
        lockNumber += 1
        isLocked = true
        owesPrompt = true
    }

    private func stayOpenUnprotected() {
        isLocked = false
        owesPrompt = false
        onUnprotected()
    }
}
