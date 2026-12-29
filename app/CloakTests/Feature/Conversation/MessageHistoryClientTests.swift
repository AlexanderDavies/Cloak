import Testing
import Foundation
@testable import Cloak

@Suite struct MessageHistoryClientTests {

    // MARK: - Fixture decode

    @Test func decodesBacklogPageFromFixture() async throws {
        let url = try #require(
            Bundle(for: BundleToken.self).url(forResource: "slice3-message-history", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let client = HTTPMessageHistoryClient(
            baseURL: try #require(URL(string: "http://localhost")),
            runner: StubRunner(response: data))

        let page = try await client.fetchHistory(cursor: nil, limit: 50, accessToken: "t")

        #expect(page.hasMore == false)
        #expect(page.hasMessagesForEarlierKeys == false)
        #expect(page.messagesExpiredAt == nil)
        #expect(page.messages.count == 1)
        let message = try #require(page.messages.first)
        #expect(message.messageId == "11111111-1111-1111-1111-111111111111")
        #expect(message.fromSub == "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        #expect(message.fromDeviceId == 1)
        #expect(message.toDeviceId == 1)
        #expect(message.messageType == .preKey)
        #expect(message.conversationId == "32eaa687f333efc245cc57c857f22ca5fb0e4757ea0a3c147ee2b6da131f77d0")
        #expect(message.ciphertext == "BASE64_OPAQUE")
        #expect(message.cursor.isEmpty == false)
    }

    @Test func historyWithoutTheEarlierKeysField_readsFalse() async throws {
        let page = try await fetchPage("""
        { "data": { "messages": [], "hasMore": false }, "errors": null, "traceId": null }
        """)

        #expect(page.hasMessagesForEarlierKeys == false)
    }

    @Test func historyReportingEarlierKeys_readsTrue() async throws {
        let page = try await fetchPage("""
        { "data": { "messages": [], "hasMore": false, "hasMessagesForEarlierKeys": true },
          "errors": null, "traceId": null }
        """)

        #expect(page.hasMessagesForEarlierKeys)
    }

    /// The server gives 6 or 3 digits of a second, or none when they would be zero.
    @Test("spec:message-history/time-without-fractional-seconds-is-read", arguments: [
        ("2026-12-27T03:04:05Z", 1_798_340_645.0),
        ("2026-12-27T03:04:05.678Z", 1_798_340_645.678),
        ("2026-12-27T03:04:05.678901Z", 1_798_340_645.678901)
    ])
    func expiryTime_isReadWithAndWithoutFraction(text: String, secondsSince1970: Double) async throws {
        let page = try await fetchPage("""
        { "data": { "messages": [], "hasMore": false, "messagesExpiredAt": "\(text)" } }
        """)

        let expiredAt = try #require(page.messagesExpiredAt)
        // Foundation keeps milliseconds.
        #expect(abs(expiredAt.timeIntervalSince1970 - secondsSince1970) < 0.001)
    }

    @Test(arguments: ["", #", "messagesExpiredAt": null"#])
    func historyWithoutAnExpiryTime_readsNil(field: String) async throws {
        let page = try await fetchPage("""
        { "data": { "messages": [], "hasMore": false\(field) } }
        """)

        #expect(page.messagesExpiredAt == nil)
    }

    /// The page's messages matter more than the notice: failing the page would have it fetched again for ever.
    @Test(arguments: [#""yesterday""#, "1798340645", "true", "[]", "{}"])
    func unreadableExpiryTime_readsNil_andKeepsThePage(value: String) async throws {
        let page = try await fetchPage("""
        { "data": { "messages": [], "hasMore": true, "messagesExpiredAt": \(value) } }
        """)

        #expect(page.messagesExpiredAt == nil)
        #expect(page.hasMore)
    }

    private func fetchPage(_ body: String) async throws -> BacklogPage {
        let client = HTTPMessageHistoryClient(
            baseURL: try #require(URL(string: "https://api")),
            runner: StubRunner(response: Data(body.utf8)))
        return try await client.fetchHistory(cursor: nil, limit: 50, accessToken: "t")
    }

    // MARK: - HTTP request shape

    @Test func fetchHistorySendsBearerTokenAndLimit() async throws {
        let emptyPage = Data("""
        { "data": { "messages": [], "hasMore": false }, "errors": null, "traceId": null }
        """.utf8)
        let stub = StubRunner(response: emptyPage)
        let client = HTTPMessageHistoryClient(
            baseURL: try #require(URL(string: "https://api")),
            runner: stub)

        _ = try await client.fetchHistory(cursor: nil, limit: 50, accessToken: "my-token")

        let request = try #require(stub.lastRequest)
        #expect(request.httpMethod == "GET")
        #expect(request.timeoutInterval == 15)
        #expect(request.url?.path == "/v1/messages")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer my-token")
        let requestURL = try #require(request.url)
        let components = try #require(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
        let queryItems = try #require(components.queryItems)
        #expect(queryItems.contains(URLQueryItem(name: "limit", value: "50")))
        #expect(queryItems.contains { $0.name == "cursor" } == false)
    }

    /// A dropped cursor would make the client silently re-pull page 1 forever, so this asserts the
    /// cursor is actually present (and correctly percent-encoded) on the request URL, not just passed
    /// as a parameter and forgotten.
    @Test func fetchHistoryPlacesCursorInRequestQuery() async throws {
        let emptyPage = Data("""
        { "data": { "messages": [], "hasMore": false }, "errors": null, "traceId": null }
        """.utf8)
        let stub = StubRunner(response: emptyPage)
        let client = HTTPMessageHistoryClient(
            baseURL: try #require(URL(string: "https://api")),
            runner: stub)
        let hostileCursor = "abc+def/ghi==&x=y"

        _ = try await client.fetchHistory(cursor: hostileCursor, limit: 10, accessToken: "t")

        let request = try #require(stub.lastRequest)
        let requestURL = try #require(request.url)
        let components = try #require(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
        let queryItems = try #require(components.queryItems)
        #expect(queryItems.contains(URLQueryItem(name: "cursor", value: hostileCursor)))
        #expect(queryItems.contains(URLQueryItem(name: "limit", value: "10")))
    }
}

// MARK: - Test helpers

private final class StubRunner: HTTPGetRunner, @unchecked Sendable {
    let response: Data
    private(set) var lastRequest: URLRequest?

    init(response: Data) {
        self.response = response
    }

    func get(_ request: URLRequest) async throws -> Data {
        lastRequest = request
        return response
    }
}

/// Locates the test bundle (Swift Testing has no XCTestCase `Self.self` anchor).
private final class BundleToken {}
