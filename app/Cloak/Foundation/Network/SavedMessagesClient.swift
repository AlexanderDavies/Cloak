import Foundation
import OSLog

/// Tells the server which messages this device no longer needs from it (docs/contracts/feature4-saved-messages.md).
protocol SavedMessagesClient: Sendable {
    /// - Parameters:
    ///   - messageIds: 1 to 200 of them.
    ///   - deviceId: the device number the messages were addressed to.
    func confirm(_ messageIds: [String], deviceId: UInt32, accessToken: String) async throws
}

/// Calls `POST /v1/messages/saved` with a bearer token. Safe to repeat. A failure is logged with the server's codes
/// and `traceId` and rethrown unchanged.
struct HTTPSavedMessagesClient: SavedMessagesClient {
    private static let log = Log.logger(category: "network")
    private static let timeout: TimeInterval = 15

    private struct Body: Encodable {
        let deviceId: UInt32
        let messageIds: [String]
    }

    let baseURL: URL
    let runner: HTTPRunner

    func confirm(_ messageIds: [String], deviceId: UInt32, accessToken: String) async throws {
        let url = baseURL.appendingPathComponent("v1/messages/saved")
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(deviceId: deviceId, messageIds: messageIds))
        do {
            try await runner.send(request)
        } catch {
            Self.log.requestFailed("messages.confirm", error)
            throw error
        }
    }
}
