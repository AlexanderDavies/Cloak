import Foundation
import OSLog

/// Why renewing or ending a sign-in failed: the only error a `TokenService` throws.
enum RenewalError: Error, Equatable, Sendable {
    /// Keycloak answered `invalid_grant`: the sign-in has ended. Any doubt is another case.
    case rejected
    /// The device has no usable network.
    case offline
    /// Keycloak cannot be reached, is too slow, or reported itself down or busy.
    case unavailable
    /// Anything else.
    case failed
}

/// Renews and ends sign-ins in Keycloak (keel-ios:auth-and-security).
protocol TokenService: Sendable {
    /// Throws only ``RenewalError``.
    func renew(_ tokens: AuthTokens) async throws -> AuthTokens
    /// Ends this one sign-in; the account's others carry on. Throws only ``RenewalError``.
    func end(_ tokens: AuthTokens) async throws
}

/// Posts a request and returns the reply whatever its status, since an OAuth error body says why.
protocol HTTPFormRunner: Sendable {
    func post(_ request: URLRequest) async throws -> (body: Data, status: Int)
}

/// Calls the Keycloak realm's token and logout endpoints as a public client. No retries: a renewal token works
/// once, so sending it again after a lost reply would end the session.
struct KeycloakTokenClient: TokenService {
    private static let log = Log.logger(category: "auth")
    private static let timeout: TimeInterval = 10
    /// RFC 3986's unreserved characters: everything else is encoded, so '+', '&' and '=' arrive as themselves.
    private static let formAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private let issuer: URL
    private let clientId: String
    private let runner: HTTPFormRunner
    private let now: @Sendable () -> Date

    init(issuer: URL, clientId: String, runner: HTTPFormRunner, now: @escaping @Sendable () -> Date) {
        self.issuer = issuer
        self.clientId = clientId
        self.runner = runner
        self.now = now
    }

    func renew(_ tokens: AuthTokens) async throws -> AuthTokens {
        // Read before sending, so the expiry is never later than Keycloak's.
        let sentAt = now()
        do {
            let body = try await post("token", [
                ("grant_type", "refresh_token"),
                ("client_id", clientId),
                ("refresh_token", tokens.refreshToken)
            ])
            let reply = try JSONDecoder().decode(TokenReply.self, from: body)
            return AuthTokens(
                accessToken: reply.accessToken,
                refreshToken: reply.refreshToken,
                accessTokenExpiry: sentAt.addingTimeInterval(reply.expiresIn))
        } catch {
            Self.log.requestFailed("auth.renew", error)
            throw Self.renewalError(for: error)
        }
    }

    func end(_ tokens: AuthTokens) async throws {
        do {
            // Not the revocation endpoint: for a long-lived sign-in Keycloak 26 then ends every one the account has
            // with this client, so refusing someone here would sign them out on their own iPhone.
            _ = try await post("logout", [
                ("client_id", clientId),
                ("refresh_token", tokens.refreshToken)
            ])
        } catch {
            Self.log.requestFailed("auth.end", error)
            throw Self.renewalError(for: error)
        }
    }

    /// Returns a 2xx reply's body; any other status throws `HTTPStatusError`.
    private func post(_ endpoint: String, _ fields: [(name: String, value: String)]) async throws -> Data {
        var request = URLRequest(url: issuer.appendingPathComponent("protocol/openid-connect/\(endpoint)"))
        request.httpMethod = "POST"
        request.timeoutInterval = Self.timeout
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.map { "\($0.name)=\(Self.formEncoded($0.value))" }
            .joined(separator: "&").utf8)

        let reply = try await runner.post(request)
        guard (200..<300).contains(reply.status) else {
            // Only the one code that matters is kept, so no other text from the body can reach the log.
            let invalidGrant = (try? JSONDecoder().decode(ErrorReply.self, from: reply.body))?.error == "invalid_grant"
            throw HTTPStatusError(status: reply.status, codes: invalidGrant ? ["invalid_grant"] : [])
        }
        return reply.body
    }

    private static func formEncoded(_ value: String) -> String {
        guard let encoded = value.addingPercentEncoding(withAllowedCharacters: formAllowed) else {
            preconditionFailure("a Swift string is always percent-encodable")
        }
        return encoded
    }

    private static func renewalError(for error: any Error) -> RenewalError {
        switch error {
        case let status as HTTPStatusError:
            switch status.status {
            case 400 where status.codes.contains("invalid_grant"): return .rejected
            case 429, 500...599: return .unavailable
            default: return .failed
            }
        case let url as URLError:
            switch URLErrorCause(url.code) {
            case .offline: return .offline
            case .unreachable: return .unavailable
            case nil: return .failed
            }
        default:
            return .failed
        }
    }
}

private struct TokenReply: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: TimeInterval

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

private struct ErrorReply: Decodable {
    let error: String
}
