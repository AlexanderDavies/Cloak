import Foundation
@testable import Cloak

// Test doubles for BacklogSyncTests.
final class FakeMessageHistoryClient: MessageHistoryClient, @unchecked Sendable {
    private var pages: [BacklogPage]
    private(set) var requestedCursors: [String?] = []
    private(set) var accessTokens: [String] = []
    /// The request (counting from 1) to refuse with 401.
    private let refusedRequest: Int?

    /// What happens while a request is on its way.
    private let onFetch: () -> Void

    init(pages: [BacklogPage], refusedRequest: Int? = nil, onFetch: @escaping () -> Void = {}) {
        self.pages = pages
        self.refusedRequest = refusedRequest
        self.onFetch = onFetch
    }

    func fetchHistory(cursor: String?, limit: Int, accessToken: String) async throws -> BacklogPage {
        requestedCursors.append(cursor)
        accessTokens.append(accessToken)
        onFetch()
        if requestedCursors.count == refusedRequest { throw HTTPStatusError(status: 401) }
        guard !pages.isEmpty else { return BacklogPage(messages: [], hasMore: false) }
        return pages.removeFirst()
    }
}

struct FailingMessageHistoryClient: MessageHistoryClient {
    private struct Offline: Error {}

    func fetchHistory(cursor: String?, limit: Int, accessToken: String) async throws -> BacklogPage {
        throw Offline()
    }
}
