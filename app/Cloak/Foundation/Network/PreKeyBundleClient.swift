import Foundation
import OSLog

/// Server-side pre-key bundle returned by `GET /v1/keys/{sub}`.
/// Used by the SessionEstablisher (C5) to run PQXDH.
struct RemotePreKeyBundle: Codable, Equatable, Sendable {
    struct SignedPreKey: Codable, Equatable, Sendable {
        let keyId: UInt32
        let publicKey: String
        let signature: String
    }

    struct OneTimePreKey: Codable, Equatable, Sendable {
        let keyId: UInt32
        let publicKey: String
    }

    struct KyberPreKey: Codable, Equatable, Sendable {
        let keyId: UInt32
        let publicKey: String
        let signature: String
    }

    let registrationId: UInt32
    let deviceId: UInt32
    let identityKey: String
    let signedPreKey: SignedPreKey
    /// `nil` when the server's one-time-prekey pool is exhausted.
    let oneTimePreKey: OneTimePreKey?
    /// Always present — last-resort Kyber key.
    let kyberPreKey: KyberPreKey
}

/// Fetch boundary (keel-ios:api-and-errors). Mockable; the real HTTP runner is the platform edge.
protocol PreKeyBundleClient: Sendable {
    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle
}

/// Minimal GET-returning-body seam so the client is unit-testable without a server.
protocol HTTPGetRunner: Sendable {
    func get(_ request: URLRequest) async throws -> Data
}

/// Fetches the remote pre-key bundle for a given subject (user UUID).
/// Calls `GET /v1/keys/{sub}` with a bearer token and unwraps the server's envelope. A failure is logged
/// with the server's codes and `traceId` (never the `sub`) and rethrown unchanged.
struct HTTPPreKeyBundleClient: PreKeyBundleClient {
    private static let log = Log.logger(category: "network")
    /// While new keys are fetched for a refused message, newer messages to the same contact wait behind it.
    private static let timeout: TimeInterval = 10

    let baseURL: URL
    let runner: HTTPGetRunner

    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle {
        let url = baseURL.appendingPathComponent("v1/keys/\(sub)")
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        do {
            return try WrappedResponse<RemotePreKeyBundle>.data(from: try await runner.get(request))
        } catch {
            Self.log.requestFailed("keys.fetchBundle", error)
            throw error
        }
    }
}
