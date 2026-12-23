import Foundation

/// What keeps a user signed in: the short-lived access token and the single-use token that renews it.
struct AuthTokens: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    let accessTokenExpiry: Date

    var subject: String? { JWT.subject(of: accessToken) }
}
