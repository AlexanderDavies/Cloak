import Foundation
import OSLog

/// A user resolved from a handle (exact email address or username).
struct ResolvedRecipient: Codable, Equatable, Hashable, Sendable {
    let sub: String
    let deviceId: UInt32
}

/// Errors returned by `UserLookupClient` (keel-ios:api-and-errors §14.1): no HTTP, URL or decoding error leaves the
/// client.
enum UserLookupError: Error, Equatable {
    /// No user was found for the given handle.
    case notFound
    /// The device could not reach the network.
    case offline
    /// The server refused the access token (401).
    case unauthorized
    /// The server or one of its dependencies is unavailable (5xx), it is rate limiting the caller (429), or it
    /// cannot be reached or timed out while the device is online.
    case unavailable
    /// Any other failure: the server's first error code and `traceId` when it sent them.
    case rejected(code: String?, traceId: String?)
}

/// Resolves a handle (exact email or username) to a `ResolvedRecipient`.
/// Mockable fetch boundary (keel-ios:api-and-errors).
protocol UserLookupClient: Sendable {
    func lookup(handle: String, accessToken: String) async throws -> ResolvedRecipient
}

/// Calls `GET /v1/users/lookup?handle=<handle>` with a bearer token and unwraps the server's
/// envelope. HTTP 404 is mapped to `UserLookupError.notFound`; any other failure is logged with the
/// server's codes and `traceId` (never the handle) and mapped to the other `UserLookupError` cases.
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
            throw Self.lookupError(for: error)
        }
    }

    /// Maps a failure to `UserLookupError`, so no transport, HTTP or decoding error reaches a view model.
    static func lookupError(for error: any Error) -> UserLookupError {
        switch error {
        case let status as HTTPStatusError:
            switch status.status {
            case 401: return .unauthorized
            case 429, 500...599: return .unavailable
            default: return .rejected(code: status.codes.first, traceId: status.traceId)
            }
        case let url as URLError where offlineCodes.contains(url.code):
            return .offline
        case let url as URLError where unreachableCodes.contains(url.code):
            return .unavailable
        default:
            return .rejected(code: nil, traceId: nil)
        }
    }

    /// The URL loading codes that mean the device has no usable network.
    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff
    ]

    /// The URL loading codes that mean the device is online but the server cannot be reached or is too slow.
    private static let unreachableCodes: Set<URLError.Code> = [
        .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut
    ]
}
