@testable import Cloak

/// An in-memory ``AccessTokens``: gives out `current` until that token is refused, then `renewed`, or throws
/// `failure` instead of renewing. When `expired`, asking for a token needs that renewal too.
actor FakeAccessTokens: AccessTokens {
    private var current: String
    private let renewed: String
    private let failure: RenewalError?
    private let expired: Bool
    /// How often a request asked for a token.
    private(set) var calls = 0
    /// The refused tokens a caller asked to replace, in order.
    private(set) var refused: [String] = []

    init(_ current: String = "access-old", renewed: String = "access-new", failure: RenewalError? = nil,
         expired: Bool = false) {
        self.current = current
        self.renewed = renewed
        self.failure = failure
        self.expired = expired
    }

    func token() async throws -> String {
        calls += 1
        return expired ? try renew() : current
    }

    func token(replacing refused: String) async throws -> String {
        self.refused.append(refused)
        return refused == current ? try renew() : current
    }

    private func renew() throws -> String {
        if let failure { throw failure }
        current = renewed
        return current
    }
}
