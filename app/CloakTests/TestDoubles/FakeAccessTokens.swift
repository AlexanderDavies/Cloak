@testable import Cloak

/// An in-memory ``AccessTokens``: gives out `current` until that token is refused, then `renewed`, or throws
/// `failure` instead of renewing.
actor FakeAccessTokens: AccessTokens {
    private var current: String
    private let renewed: String
    private let failure: RenewalError?
    /// The refused tokens a caller asked to replace, in order.
    private(set) var refused: [String] = []

    init(_ current: String = "access-old", renewed: String = "access-new", failure: RenewalError? = nil) {
        self.current = current
        self.renewed = renewed
        self.failure = failure
    }

    func token() async throws -> String { current }

    func token(replacing refused: String) async throws -> String {
        self.refused.append(refused)
        if let failure { throw failure }
        if refused == current { current = renewed }
        return current
    }
}
