import Foundation
import Observation
@testable import Cloak

/// A ``SessionModel`` with its real session and lock, on fakes for Keycloak, the Keychain, the owner and Face ID.
@MainActor
final class SessionScenario: AppLockScenario {
    let clock = HandClock()
    let authenticator = FakeDeviceAuthenticator()
    /// Holds a sign-in at its save check. Whether saving is allowed is still the passcode's to say.
    let saveCheck = FakeSavePermission()
    let service: FakeTokenService
    let store: FakeSignInStore
    let owners: any DeviceOwnerStore
    let session: SignInSession
    let lock: AppLock
    let model: SessionModel
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    init(saved: AuthTokens? = nil, owners: any DeviceOwnerStore = FakeDeviceOwnerStore(),
         service: FakeTokenService = FakeTokenService()) {
        let authenticator = authenticator
        let clock = clock
        let saveCheck = saveCheck
        let date = date
        self.service = service
        self.owners = owners
        store = FakeSignInStore(saved: saved)
        session = SignInSession(service: service, store: store, background: FakeBackgroundTime(),
                                canSave: {
                                    _ = await saveCheck.answer()
                                    return await authenticator.hasPasscode
                                }, now: { date })
        lock = AppLock(authenticator: authenticator, now: { clock.instant })
        model = SessionModel(session: session, service: service, store: store, owners: owners,
                             lock: lock, authenticator: authenticator)
    }

    /// Signs in through Keycloak and finishes key setup.
    func signInAndSetUp(_ sub: String, database: SetupCompletion) async {
        await model.signedIn(.fake(sub: sub))
        model.setupFinished(database)
    }

    /// Leaves the app for `duration` and comes back to it.
    func leaveAndReturn(after duration: Duration) async {
        leave(lock, for: duration)
        await activate(lock)
    }

    /// Has Keycloak reject the running sign-in's renewal, and returns once the model has heard of it.
    func endSignIn(refusing accessToken: String) async {
        let observing = Task { await model.observeEndings() }
        _ = try? await session.token(replacing: accessToken)
        await waitUntil { self.model.needsSignIn }
        observing.cancel()
    }

    /// Has the model hear every ending so far, and returns once it has. A cancelled stream still gives out what it
    /// holds before it finishes, so an ending that is ignored needs no waiting for.
    func deliverEndings() async {
        let observing = Task { await model.observeEndings() }
        observing.cancel()
        await observing.value
    }
}

extension AuthTokens {
    /// Tokens naming `sub`, or nobody when it is `nil`. `name` tells apart two sign-ins of one account.
    static func fake(sub: String?, name: String = "first", expiresIn seconds: TimeInterval = 300) -> AuthTokens {
        let claims = sub.map { #"{"sub":"\#($0)","name":"\#(name)"}"# } ?? "{}"
        let payload = Data(claims.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return AuthTokens(accessToken: "header.\(payload).sig", refreshToken: "refresh-\(sub ?? "none")-\(name)",
                          accessTokenExpiry: Date(timeIntervalSince1970: 1_800_000_000 + seconds))
    }
}

/// Returns once `condition`, which must read observable state only, is true.
@MainActor
func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
    while !condition() {
        await withCheckedContinuation { continuation in
            withObservationTracking { _ = condition() } onChange: { continuation.resume() }
        }
    }
}
