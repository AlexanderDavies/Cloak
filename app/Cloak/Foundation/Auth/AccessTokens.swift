import Foundation

/// Gives out the signed-in user's access token, renewed when it needs to be. Both methods throw only
/// ``RenewalError``; `rejected` also when nobody is signed in.
protocol AccessTokens: Sendable {
    /// A token that is not about to expire.
    func token() async throws -> String
    /// A token to use after the server refused `refused`: renews only if that is still the current one.
    func token(replacing refused: String) async throws -> String
}

extension AccessTokens {
    /// Runs `request` with a token; on a 401 renews once and runs it once more. A second 401 fails only the
    /// request: the server also answers 401 when it cannot reach Keycloak, so it must not end the sign-in.
    func authorized<T: Sendable>(_ request: @Sendable (String) async throws -> T) async throws -> T {
        let token = try await token()
        do {
            return try await request(token)
        } catch where isRefusal(error) {
            return try await request(try await self.token(replacing: token))
        }
    }
}

/// Whether the server answered 401.
private func isRefusal(_ error: any Error) -> Bool {
    switch error {
    case let error as HTTPStatusError: error.status == 401
    case UserLookupError.unauthorized: true
    default: false
    }
}
