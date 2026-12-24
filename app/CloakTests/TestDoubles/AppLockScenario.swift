@testable import Cloak

/// A monotonic clock that moves only when a test moves it.
@MainActor
final class HandClock {
    private(set) var instant = ContinuousClock.now

    func advance(by duration: Duration) {
        instant = instant.advanced(by: duration)
    }
}

/// The steps every ``AppLock`` suite shares.
@MainActor
protocol AppLockScenario {
    var clock: HandClock { get }
    var authenticator: FakeDeviceAuthenticator { get }
}

extension AppLockScenario {
    func makeLock() -> AppLock {
        AppLock(authenticator: authenticator, now: { [clock] in clock.instant })
    }

    /// A signed-in app that is open and in use.
    func makeOpenLock() async -> AppLock {
        let lock = makeLock()
        lock.isSignedIn = true
        await lock.didActivate()
        return lock
    }

    func leave(_ lock: AppLock, for duration: Duration) {
        lock.willDeactivate()
        lock.didEnterBackground()
        clock.advance(by: duration)
    }
}
