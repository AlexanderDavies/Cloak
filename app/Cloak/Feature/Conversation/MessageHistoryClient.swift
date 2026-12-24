import Foundation
import OSLog

struct BacklogMessage: Codable, Equatable, Sendable {
    let messageId: String
    let fromSub: String
    let fromDeviceId: UInt32
    let toDeviceId: UInt32
    let messageType: SignalMessageType
    let conversationId: String
    let ciphertext: String
    let cursor: String
}

struct BacklogPage: Codable, Equatable, Sendable {
    let messages: [BacklogMessage]
    let hasMore: Bool
    /// Some messages stored for this device were made for keys it has since replaced, and are never returned.
    let hasMessagesForEarlierKeys: Bool

    init(messages: [BacklogMessage], hasMore: Bool, hasMessagesForEarlierKeys: Bool = false) {
        self.messages = messages
        self.hasMore = hasMore
        self.hasMessagesForEarlierKeys = hasMessagesForEarlierKeys
    }
}

extension BacklogPage {
    /// A server that predates the field leaves it out.
    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let earlierKeys = try fields.decodeIfPresent(Bool.self, forKey: .hasMessagesForEarlierKeys)
        self.init(
            messages: try fields.decode([BacklogMessage].self, forKey: .messages),
            hasMore: try fields.decode(Bool.self, forKey: .hasMore),
            hasMessagesForEarlierKeys: earlierKeys ?? false)
    }
}

protocol MessageHistoryClient: Sendable {
    func fetchHistory(cursor: String?, limit: Int, accessToken: String) async throws -> BacklogPage
}

/// Calls `GET /v1/messages?cursor=&limit=` with a bearer token and unwraps the server's envelope. A failure
/// is logged with the server's codes and `traceId` and rethrown unchanged.
struct HTTPMessageHistoryClient: MessageHistoryClient {
    private static let log = Log.logger(category: "network")

    let baseURL: URL
    let runner: HTTPGetRunner

    func fetchHistory(cursor: String?, limit: Int, accessToken: String) async throws -> BacklogPage {
        let base = baseURL.appendingPathComponent("v1/messages")
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            preconditionFailure("baseURL must be a valid URL")
        }
        var items = [URLQueryItem(name: "limit", value: String(limit))]
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        components.queryItems = items
        guard let url = components.url else { preconditionFailure("URLComponents must produce a URL") }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        do {
            return try WrappedResponse<BacklogPage>.data(from: try await runner.get(request))
        } catch {
            Self.log.requestFailed("messages.fetchHistory", error)
            throw error
        }
    }
}
