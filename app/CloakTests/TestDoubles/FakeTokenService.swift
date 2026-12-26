import Testing
@testable import Cloak

/// An in-memory ``TokenService``: answers each `renew` with the next queued result. When gated, `renew` holds until
/// the test calls ``release(_:with:)`` for the renewal token it was given, so a test can act while a renewal is in
/// flight without sleeping. Like the real one, it fails when the task running it is cancelled.
actor FakeTokenService: TokenService {
    typealias Reply = Result<AuthTokens, RenewalError>

    private var results: [Reply]
    private let gated: Bool
    private var held: [String: CheckedContinuation<Reply, Never>] = [:]
    private var heldWaiters: [String: CheckedContinuation<Void, Never>] = [:]
    private let endAnswer: Result<Void, RenewalError>?
    private var endFailure: (any Error)?
    /// The tokens each `end` was given, in order.
    private(set) var ended: [AuthTokens] = []
    /// The tokens each `renew` was given, in order.
    private(set) var renewals: [AuthTokens] = []

    /// - Parameter end: how `end` answers; `nil` makes any call a test failure.
    init(_ results: [Reply] = [], end: Result<Void, RenewalError>? = nil) {
        self.results = results
        endAnswer = end
        gated = false
    }

    init(gated: Bool, end: Result<Void, RenewalError>? = nil) {
        results = []
        endAnswer = end
        self.gated = gated
    }

    func renew(_ tokens: AuthTokens) async throws -> AuthTokens {
        renewals.append(tokens)
        let reply = gated ? await hold(tokens.refreshToken) : nextResult()
        guard !Task.isCancelled else { throw RenewalError.failed }
        return try reply.get()
    }

    func end(_ tokens: AuthTokens) async throws {
        ended.append(tokens)
        if let endFailure { throw endFailure }
        guard let endAnswer else {
            Issue.record("FakeTokenService: unexpected end")
            return
        }
        try endAnswer.get()
    }

    /// Makes each `end` from now on fail with an error of the test's own, whatever it was set up to answer.
    func failEnds(with error: any Error) { endFailure = error }

    /// Returns once a renewal of `refreshToken` is holding.
    func waitUntilHeld(_ refreshToken: String) async {
        guard held[refreshToken] == nil else { return }
        await withCheckedContinuation { heldWaiters[refreshToken] = $0 }
    }

    /// Answers the held renewal of `refreshToken`.
    func release(_ refreshToken: String, with reply: Reply) {
        guard let continuation = held.removeValue(forKey: refreshToken) else {
            Issue.record("FakeTokenService: nothing held to release")
            return
        }
        continuation.resume(returning: reply)
    }

    private func hold(_ refreshToken: String) async -> Reply {
        // A second renewal with a held token would leak the first continuation and hang the test: fail instead.
        guard held[refreshToken] == nil else {
            Issue.record("FakeTokenService: a renewal token was used twice")
            return .failure(.rejected)
        }
        return await withCheckedContinuation { continuation in
            held[refreshToken] = continuation
            heldWaiters.removeValue(forKey: refreshToken)?.resume()
        }
    }

    private func nextResult() -> Reply {
        guard !results.isEmpty else {
            Issue.record("FakeTokenService: renew called with no result queued")
            return .failure(.failed)
        }
        return results.removeFirst()
    }
}
