import Foundation
import Testing
@testable import Cloak

/// `POST /v1/messages/saved` (docs/contracts/feature4-saved-messages.md).
@Suite struct SavedMessagesClientTests {
    private let runner = RecordingRunner()
    private var client: HTTPSavedMessagesClient {
        HTTPSavedMessagesClient(baseURL: URL(string: "https://api")!, runner: runner)
    }
    private let ids = ["11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222"]

    @Test func confirm_sendsTheContractRequest() async throws {
        try await client.confirm(ids, deviceId: 1, accessToken: "my-token")

        let request = try #require(runner.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/v1/messages/saved")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer my-token")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.timeoutInterval == 15)
        let url = try #require(Bundle(for: FixtureBundle.self)
            .url(forResource: "feature4-saved-messages-request", withExtension: "json"))
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody))
        #expect(body as? NSDictionary == fixture as? NSDictionary)
    }

    @Test func confirm_refusedByTheServer_keepsTheStatusForTheCaller() async throws {
        let failure = HTTPStatusError(status: 400, codes: ["INVALID_REQUEST"], traceId: "trace-400")
        runner.failure = failure

        await #expect(throws: failure) {
            try await client.confirm(ids, deviceId: 1, accessToken: "my-token")
        }
    }
}

private final class RecordingRunner: HTTPRunner, @unchecked Sendable {
    // Each test awaits its one request before reading these.
    var requests: [URLRequest] = []
    var failure: (any Error)?

    func send(_ request: URLRequest) async throws {
        requests.append(request)
        if let failure { throw failure }
    }
}

private final class FixtureBundle {}
