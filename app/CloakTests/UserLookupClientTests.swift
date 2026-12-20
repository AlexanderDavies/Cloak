import Testing
import Foundation
@testable import Cloak

@Suite struct UserLookupClientTests {

    // MARK: - Fixture decode

    @Test func decodesContractFixture() throws {
        let url = try #require(
            Bundle(for: BundleToken.self).url(forResource: "slice2-user-lookup", withExtension: "json"))
        let recipient = try JSONDecoder().decode(ResolvedRecipient.self, from: Data(contentsOf: url))
        #expect(recipient.sub == "a3b4c5d6-e7f8-1234-5678-9abcdef01234")
        #expect(recipient.deviceId == 1)
    }

    // MARK: - HTTP client mock tests

    @Test func lookupIssuesCorrectRequestAndUnwrapsData() async throws {
        let wrappedJSON = """
        {
          "data": {
            "sub": "a3b4c5d6-e7f8-1234-5678-9abcdef01234",
            "deviceId": 1
          }
        }
        """
        let cannedData = Data(wrappedJSON.utf8)
        let mockRunner = MockGetRunner(result: .success(cannedData))
        let client = HTTPUserLookupClient(
            baseURL: URL(string: "https://api.example.com")!,
            runner: mockRunner)

        let recipient = try await client.lookup(handle: "alice", accessToken: "my-token")

        let lastRequest = try #require(mockRunner.lastRequest)
        #expect(lastRequest.httpMethod == "GET")
        #expect(lastRequest.url?.path == "/v1/users/lookup")
        let reqURL = try #require(lastRequest.url)
        let components = try #require(URLComponents(url: reqURL, resolvingAgainstBaseURL: false))
        let handleParam = try #require(components.queryItems?.first(where: { $0.name == "handle" }))
        #expect(handleParam.value == "alice")
        #expect(lastRequest.value(forHTTPHeaderField: "Authorization") == "Bearer my-token")
        #expect(recipient.sub == "a3b4c5d6-e7f8-1234-5678-9abcdef01234")
        #expect(recipient.deviceId == 1)
    }

    @Test func lookupURLEncodesHandleWithAtSign() async throws {
        let wrappedJSON = #"{"data":{"sub":"uuid-bob","deviceId":1}}"#
        let cannedData = Data(wrappedJSON.utf8)
        let mockRunner = MockGetRunner(result: .success(cannedData))
        let client = HTTPUserLookupClient(
            baseURL: URL(string: "https://api.example.com")!,
            runner: mockRunner)

        _ = try await client.lookup(handle: "bob@example.com", accessToken: "tok")

        let lastRequest = try #require(mockRunner.lastRequest)
        let urlString = try #require(lastRequest.url?.absoluteString)
        // '@' must be percent-encoded so the raw handle never appears verbatim in the URL
        #expect(urlString.contains("%40"))
        #expect(!urlString.contains("bob@example.com"))
    }

    @Test func lookupMaps404ToNotFound() async throws {
        let notFound = HTTPStatusError(status: 404, codes: ["NOT_FOUND"], traceId: "t")
        let mockRunner = MockGetRunner(result: .failure(notFound))
        let client = HTTPUserLookupClient(
            baseURL: URL(string: "https://api.example.com")!,
            runner: mockRunner)

        await #expect(throws: UserLookupError.notFound) {
            try await client.lookup(handle: "unknown", accessToken: "tok")
        }
    }

    @Test("spec:user-lookup/expired-session-says-sign-in-again")
    func lookupMaps401ToUnauthorized() async throws {
        let client = try client(failing: HTTPStatusError(status: 401, codes: ["UNAUTHORIZED"], traceId: "t"))
        await #expect(throws: UserLookupError.unauthorized) {
            try await client.lookup(handle: "unknown", accessToken: "tok")
        }
    }

    @Test("spec:user-lookup/unavailable-server-says-try-later", arguments: [
        HTTPStatusError(status: 500, codes: ["INTERNAL"], traceId: "t"),
        HTTPStatusError(status: 502, codes: ["UPSTREAM_REJECTED"], traceId: "t"),
        HTTPStatusError(status: 503, codes: ["DEPENDENCY_UNAVAILABLE"], traceId: "t"),
        HTTPStatusError(status: 429, codes: ["RATE_LIMITED"], traceId: "t")
    ])
    func lookupMapsServerErrorsAndRateLimitToUnavailable(failure: HTTPStatusError) async throws {
        let client = try client(failing: failure)
        await #expect(throws: UserLookupError.unavailable) {
            try await client.lookup(handle: "unknown", accessToken: "tok")
        }
    }

    @Test(arguments: [
        (HTTPStatusError(status: 400, codes: ["INVALID_HANDLE"], traceId: "trace-400"),
         UserLookupError.rejected(code: "INVALID_HANDLE", traceId: "trace-400")),
        (HTTPStatusError(status: 403), .rejected(code: nil, traceId: nil))
    ])
    func lookupMapsOtherStatusesToRejected(failure: HTTPStatusError, expected: UserLookupError) async throws {
        let client = try client(failing: failure)
        await #expect(throws: expected) {
            try await client.lookup(handle: "unknown", accessToken: "tok")
        }
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
                      .internationalRoamingOff])
    func lookupMapsNoNetworkToOffline(code: URLError.Code) async throws {
        let client = try client(failing: URLError(code))
        await #expect(throws: UserLookupError.offline) {
            try await client.lookup(handle: "unknown", accessToken: "tok")
        }
    }

    /// The device is online but the server cannot be reached or is too slow: the server is unavailable.
    @Test(arguments: [URLError.Code.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut])
    func lookupMapsUnreachableServerToUnavailable(code: URLError.Code) async throws {
        let client = try client(failing: URLError(code))
        await #expect(throws: UserLookupError.unavailable) {
            try await client.lookup(handle: "unknown", accessToken: "tok")
        }
    }

    @Test func lookupMapsAnyOtherFailureToRejected() async throws {
        struct Unexpected: Error {}
        for failure: any Error in [URLError(.badServerResponse), Unexpected()] {
            let client = try client(failing: failure)
            await #expect(throws: UserLookupError.rejected(code: nil, traceId: nil)) {
                try await client.lookup(handle: "unknown", accessToken: "tok")
            }
        }
    }

    @Test func lookupMapsAnUndecodableBodyToRejected() async throws {
        let client = HTTPUserLookupClient(
            baseURL: try #require(URL(string: "https://api.example.com")),
            runner: MockGetRunner(result: .success(Data("not json".utf8))))
        await #expect(throws: UserLookupError.rejected(code: nil, traceId: nil)) {
            try await client.lookup(handle: "unknown", accessToken: "tok")
        }
    }

    private func client(failing failure: any Error) throws -> HTTPUserLookupClient {
        HTTPUserLookupClient(
            baseURL: try #require(URL(string: "https://api.example.com")),
            runner: MockGetRunner(result: .failure(failure)))
    }
}

// MARK: - Test helpers

private final class MockGetRunner: HTTPGetRunner, @unchecked Sendable {
    var lastRequest: URLRequest?
    var result: Result<Data, Error>

    init(result: Result<Data, Error>) {
        self.result = result
    }

    func get(_ request: URLRequest) async throws -> Data {
        lastRequest = request
        return try result.get()
    }
}

/// Locates the test bundle (Swift Testing has no XCTestCase `Self.self` anchor).
private final class BundleToken {}
