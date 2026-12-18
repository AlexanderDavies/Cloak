import Foundation
import OSLog

/// A user resolved from a handle (exact email address or username).
struct ResolvedRecipient: Codable, Equatable, Hashable, Sendable {
    let sub: String
    let deviceId: UInt32
}

/// Errors returned by `UserLookupClient`.
enum UserLookupError: Error, Equatable {
    /// No user was found for the given handle.
    case notFound
}

/// Resolves a handle (exact email or username) to a `ResolvedRecipient`.
/// Mockable fetch boundary (keel-ios:api-and-errors).
protocol UserLookupClient: Sendable {
    func lookup(handle: String, accessToken: String) async throws -> ResolvedRecipient
}

/// Calls `GET /v1/users/lookup?handle=<handle>` with a bearer token and unwraps the server's
/// envelope. HTTP 404 is mapped to `UserLookupError.notFound`; any other failure is logged with the
/// server's codes and `traceId` (never the handle) and rethrown unchanged.
struct HTTPUserLookupClient: UserLookupClient {
    private static let log = Log.logger(category: "network")

    let baseURL: URL
    let runner: HTTPGetRunner

    func lookup(handle: String, accessToken: String) async throws -> ResolvedRecipient {
        let base = baseURL.appendingPathComponent("v1/users/lookup")
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            preconditionFailure("baseURL must be a valid URL")
        }
        // Use percentEncodedQueryItems so that characters like '@' that are valid in RFC 3986
        // query strings but ambiguous in query components are always percent-encoded.
        var queryComponentAllowed = CharacterSet.urlQueryAllowed
        queryComponentAllowed.remove(charactersIn: "@+&=?#[]")
        let encodedHandle = handle.addingPercentEncoding(withAllowedCharacters: queryComponentAllowed) ?? handle
        components.percentEncodedQueryItems = [URLQueryItem(name: "handle", value: encodedHandle)]
        guard let resolvedURL = components.url else {
            preconditionFailure("URLComponents must produce a valid URL")
        }
        var request = URLRequest(url: resolvedURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        do {
            return try WrappedResponse<ResolvedRecipient>.data(from: try await runner.get(request))
        } catch let error as HTTPStatusError where error.status == 404 {
            throw UserLookupError.notFound
        } catch {
            Self.log.requestFailed("users.lookup", error)
            throw error
        }
    }
}
