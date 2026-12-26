import Foundation

/// The running sign-in, and the only thing in the app that renews it. A renewal token works once: using one twice, or
/// losing the reply, closes the user's whole session. So there is one renewal at a time, and once started it finishes
/// and is saved whatever happens to the request that asked for it.
///
/// Every `await` lets another call in, so whatever follows one first checks that the sign-in it began with is still
/// the current one: a newer sign-in is never replaced, deleted or ended by an older one's result.
actor SignInSession: AccessTokens {
    private static let log = Log.logger(category: "auth")
    /// A token this close to its expiry is renewed first, so it does not run out on the way to the server.
    private static let renewalMargin: TimeInterval = 30

    private let service: TokenService
    private let store: SignInStore
    private let background: BackgroundTime
    private let canSave: @Sendable () async -> Bool
    private let now: @Sendable () -> Date

    /// The sign-in that ended, each time Keycloak rejects a renewal. It is delivered later, when a newer sign-in may
    /// have begun. Finishes with the session, or when the user signs out.
    nonisolated let endings: AsyncStream<UUID>
    private let endingsContinuation: AsyncStream<UUID>.Continuation

    /// `nil` before a sign-in and after one has ended.
    private var tokens: AuthTokens?
    /// Names the current sign-in, whatever its renewals, to tell whether a newer one arrived during an `await`.
    private var signIn = UUID()
    /// Counts deletions of the saved copy, to tell whether one happened during an `await`.
    private var deletions = 0
    /// The current sign-in's renewal, while it runs.
    private var renewal: Task<AuthTokens, any Error>?
    /// Signing out is final: the saved copy may by then belong to another session, so this one leaves it alone.
    private var isSignedOut = false

    init(service: TokenService, store: SignInStore, background: BackgroundTime,
         canSave: @escaping @Sendable () async -> Bool, now: @escaping @Sendable () -> Date) {
        self.service = service
        self.store = store
        self.background = background
        self.canSave = canSave
        self.now = now
        (endings, endingsContinuation) = AsyncStream.makeStream()
    }

    deinit { endingsContinuation.finish() }

    /// Starts a new sign-in, and saves it if saving is allowed. It can end before this returns; `endings` then names
    /// `started`.
    func begin(_ tokens: AuthTokens, as started: UUID) async {
        restore(tokens, as: started)
        let deleted = deletions
        let allowed = await canSave()
        // A renewal may have saved newer tokens meanwhile; these are used up then.
        guard signIn == started, self.tokens == tokens, deletions == deleted else { return }
        save(tokens, allowed: allowed)
    }

    /// Starts a sign-in that came from the store, so it is not saved again.
    func restore(_ tokens: AuthTokens, as started: UUID) {
        guard !isSignedOut else { return }
        signIn = started
        self.tokens = tokens
        // An older sign-in's renewal still runs to its end, but nobody new waits for it.
        renewal = nil
    }

    /// Deletes the saved copy; the running sign-in carries on. A save already waiting for permission is dropped, so it
    /// cannot put the copy back; the next renewal asks again.
    func deleteSaved() {
        guard !isSignedOut else { return }
        deletions += 1
        do {
            try store.delete()
        } catch {
            Self.log.error("Saved sign-in delete failed \(Log.kind(of: error), privacy: .public)")
        }
    }

    /// Signs out for good: when this returns, the tokens are gone and the session is of no more use. The saved copy is
    /// deleted too; a delete that fails is logged and left for the next launch. The returned task tells Keycloak, once
    /// and as best it can.
    @discardableResult
    func signOut() -> Task<Void, Never> {
        let ending = tokens
        let renewing = renewal
        deleteSaved()
        isSignedOut = true
        tokens = nil
        renewal = nil
        // A renewal or save check still running no longer belongs to the current sign-in, so it saves nothing.
        signIn = UUID()
        endingsContinuation.finish()
        return Task { [service, background] in
            guard let ending else { return }
            do {
                try await background.run {
                    guard let latest = await Self.latest(of: ending, after: renewing) else { return }
                    try await service.end(latest)
                }
            } catch {
                Self.log.error("Signed-out sign-in not ended \(Log.kind(of: error), privacy: .public)")
            }
        }
    }

    /// The tokens that can still end the sign-in once `renewal` is over: a renewal uses the old ones up. `nil` when
    /// Keycloak has already ended it.
    private static func latest(
        of tokens: AuthTokens, after renewal: Task<AuthTokens, any Error>?
    ) async -> AuthTokens? {
        switch await renewal?.result {
        case nil: tokens
        case .success(let new): new
        case .failure(RenewalError.rejected): nil
        // Keycloak may never have seen the renewal, so the old tokens are worth a try.
        case .failure: tokens
        }
    }

    func token() async throws -> String {
        guard let tokens else { throw RenewalError.rejected }
        let isFresh = tokens.accessTokenExpiry.timeIntervalSince(now()) > Self.renewalMargin
        // During a renewal even an unexpired token is out of date: the server refused it.
        if isFresh, renewal == nil { return tokens.accessToken }
        return try await renewed(tokens)
    }

    func token(replacing refused: String) async throws -> String {
        guard let tokens, tokens.accessToken == refused else { return try await token() }
        return try await renewed(tokens)
    }

    /// The running renewal's token, starting the renewal if there is none.
    private func renewed(_ tokens: AuthTokens) async throws -> String {
        let started = signIn
        let result = await (renewal ?? startRenewal(of: tokens)).result
        // A newer sign-in arrived: the old one's result says nothing about it.
        guard signIn == started else { return try await token() }
        return try result.get().accessToken
    }

    /// Unstructured, so that cancelling a request does not cancel the renewal it shares.
    private func startRenewal(of tokens: AuthTokens) -> Task<AuthTokens, any Error> {
        let started = signIn
        let task = Task {
            defer { if signIn == started { renewal = nil } }
            return try await background.run { try await self.renew(tokens, of: started) }
        }
        renewal = task
        return task
    }

    /// Renews, saves, then publishes the new tokens.
    private func renew(_ old: AuthTokens, of started: UUID) async throws -> AuthTokens {
        do {
            let new = try await service.renew(old)
            let deleted = deletions
            let allowed = await canSave()
            if signIn == started {
                if deletions == deleted { save(new, allowed: allowed) }
                tokens = new
            }
            return new
        } catch {
            let reason = error as? RenewalError ?? .failed
            Self.log.error("Sign-in renewal failed \(Log.kind(of: reason), privacy: .public)")
            if reason == .rejected, signIn == started { end() }
            throw reason
        }
    }

    private func end() {
        tokens = nil
        deleteSaved()
        endingsContinuation.yield(signIn)
    }

    /// When the tokens are not saved, any saved copy is out of date and could only be rejected, so it is deleted.
    private func save(_ tokens: AuthTokens, allowed: Bool) {
        guard allowed else { return deleteSaved() }
        do {
            try store.save(tokens)
        } catch {
            Self.log.error("Sign-in save failed \(Log.kind(of: error), privacy: .public)")
            deleteSaved()
        }
    }
}
