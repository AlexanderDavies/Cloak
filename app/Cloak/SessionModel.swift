import Foundation
import Observation
import OSLog

/// Decides what the app shows: which stage the signed-in user has reached, and whether the sign-in screen covers it.
/// It joins the saved sign-in, the device's owner and the lock, and fails closed: nothing shows before ``launch()``
/// has read the saved sign-in and locked.
@MainActor
@Observable
final class SessionModel {
    enum Stage: Equatable {
        case signedOut
        case settingUp(sub: String)
        case ready(sub: String)
        case keysUnavailable
        case storageUnavailable
    }

    private static let log = Log.logger(category: "session")

    private(set) var stage: Stage = .signedOut
    /// The sign-in has ended: the sign-in screen covers the stage, which is kept for the same account's return.
    private(set) var needsSignIn = false
    private(set) var notice: SignInNotice?
    /// Goes up each time the owner signs in again after an ended sign-in, so the screens kept underneath catch up.
    private(set) var signedInAgainCount = 0
    private var hasLaunched = false

    private let session: SignInSession
    private let service: TokenService
    private let store: SignInStore
    private let owners: DeviceOwnerStore
    private let lock: AppLock
    private let authenticator: DeviceAuthenticator
    @ObservationIgnored private var isLaunching = false
    /// The sign-in in use, which only its own ending ends; `nil` once it has.
    @ObservationIgnored private var signIn: UUID?

    init(session: SignInSession, service: TokenService, store: SignInStore, owners: DeviceOwnerStore,
         lock: AppLock, authenticator: DeviceAuthenticator) {
        self.session = session
        self.service = service
        self.store = store
        self.owners = owners
        self.lock = lock
        self.authenticator = authenticator
        lock.onUnprotected = { Task { await session.deleteSaved() } }
    }

    var showsSignIn: Bool { hasLaunched && (stage == .signedOut || needsSignIn) }

    /// Key setup makes the first network request, so it waits for the unlock. It starts afresh after a lock or a new
    /// sign-in, which is safe: it resumes from the stored keys.
    var runsSetup: Bool {
        guard case .settingUp = stage else { return false }
        return hasLaunched && !needsSignIn && !lock.isLocked
    }

    /// Whether the cover must be up.
    var hidesContent: Bool { !hasLaunched || lock.isCovered }

    /// Whether the user can see the stage: neither the cover nor the sign-in screen is over it.
    var isStageInFront: Bool { !hidesContent && !showsSignIn }

    // MARK: - Launching

    /// Restores the saved sign-in behind the lock. Only the first call does anything: later, the saved copy can be a
    /// renewal token that is already used.
    func launch() async {
        guard !isLaunching else { return }
        isLaunching = true
        await restoreSignIn()
        hasLaunched = true
        // Does nothing unless the app was already active; otherwise the prompt follows its activation.
        await lock.promptIfNeeded()
    }

    private func restoreSignIn() async {
        let saved: AuthTokens?
        do {
            saved = try store.load()
        } catch {
            Self.log.error("Saved sign-in read failed \(Log.kind(of: error), privacy: .public)")
            return
        }
        guard let saved else { return }
        guard authenticator.hasPasscode else { return await session.deleteSaved() }
        let owner: String?
        do {
            owner = try owners.owner()
        } catch {
            Self.log.error("Device owner read failed \(Log.kind(of: error), privacy: .public)")
            stage = .storageUnavailable
            return
        }
        guard let sub = saved.subject, sub == owner else { return await session.deleteSaved() }
        // Before the first `await`, so the app cannot become active unlocked in between.
        lock.isSignedIn = true
        lock.lockAtLaunch()
        let started = UUID()
        signIn = started
        await session.restore(saved, as: started)
        stage = .settingUp(sub: sub)
    }

    // MARK: - Signing in

    /// A new attempt clears the notice, so the same one arriving again counts as a change.
    func signInStarted() {
        notice = nil
    }

    /// Accepts a new Keycloak sign-in if its account may use this device.
    func signedIn(_ tokens: AuthTokens) async {
        notice = nil
        guard let sub = tokens.subject else {
            Self.log.error("Sign-in refused: its token names no account")
            notice = .failed
            return await end(tokens)
        }
        do {
            if let owner = try owners.owner() {
                guard owner == sub else {
                    // Explained first: ending it can take as long as its timeout.
                    notice = .otherAccount
                    return await end(tokens)
                }
            } else {
                try owners.setOwner(sub)
            }
        } catch {
            Self.log.error("Device owner check failed \(Log.kind(of: error), privacy: .public)")
            stage = .storageUnavailable
            needsSignIn = false
            return await end(tokens)
        }
        lock.isSignedIn = true
        let started = UUID()
        signIn = started
        await session.begin(tokens, as: started)
        // A kept screen can use the tokens before `begin` returns, and Keycloak can reject them: that ending stands.
        guard signIn == started else { return }
        if stage != .ready(sub: sub) { stage = .settingUp(sub: sub) }
        if needsSignIn { signedInAgainCount += 1 }
        needsSignIn = false
    }

    /// Best effort: the tokens are dropped either way.
    private func end(_ tokens: AuthTokens) async {
        do {
            try await service.end(tokens)
        } catch {
            Self.log.error("Refused sign-in not ended \(Log.kind(of: error), privacy: .public)")
        }
    }

    func setupFinished(_ completion: SetupCompletion) {
        guard case let .settingUp(sub) = stage else { return }
        switch completion {
        case .ready: stage = .ready(sub: sub)
        case .keysUnavailable: stage = .keysUnavailable
        }
    }

    // MARK: - Endings

    /// Shows the sign-in screen each time Keycloak ends the sign-in in use; an older one's ending can arrive late and
    /// is ignored. Run it once, for the life of the app: cancelling it finishes the session's stream for good.
    func observeEndings() async {
        for await ended in session.endings where ended == signIn {
            signIn = nil
            lock.isSignedIn = false
            needsSignIn = true
            notice = .ended
        }
    }
}
