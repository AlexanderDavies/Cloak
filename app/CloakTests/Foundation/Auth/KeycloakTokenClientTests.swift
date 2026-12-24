import Testing
import Foundation
@testable import Cloak

@Suite struct KeycloakTokenClientTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let renewed = #"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":300}"#

    private let tokens = AuthTokens(
        accessToken: "old-access", refreshToken: "ref+resh&token=1", accessTokenExpiry: now)

    private func client(_ runner: FakeFormRunner) throws -> KeycloakTokenClient {
        KeycloakTokenClient(
            issuer: try #require(URL(string: "https://id.example.com/realms/cloak")),
            clientId: "cloak-ios",
            runner: runner,
            now: { Self.now })
    }

    /// The decoded `application/x-www-form-urlencoded` body.
    private func form(_ request: URLRequest) throws -> [String: String] {
        let body = try #require(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        var fields: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let parts = pair.split(separator: "=", omittingEmptySubsequences: false)
            try #require(parts.count == 2)
            let name = String(parts[0])
            #expect(fields[name] == nil)
            fields[name] = try #require(String(parts[1]).removingPercentEncoding)
        }
        return fields
    }

    @Test func renew_postsTheRefreshGrant() async throws {
        let runner = FakeFormRunner(status: 200, body: Self.renewed)

        _ = try await client(runner).renew(tokens)

        let request = try #require(await runner.requests.first)
        #expect(await runner.requests.count == 1)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString
            == "https://id.example.com/realms/cloak/protocol/openid-connect/token")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(request.timeoutInterval == 10)
        #expect(try form(request) == [
            "grant_type": "refresh_token",
            "client_id": "cloak-ios",
            "refresh_token": "ref+resh&token=1"
        ])
        // A '+' left as it is would reach the server as a space.
        let body = try #require(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(body.contains("ref%2Bresh%26token%3D1"))
    }

    @Test func renew_returnsTheNewTokens() async throws {
        let renewed = try await client(FakeFormRunner(status: 200, body: Self.renewed)).renew(tokens)

        #expect(renewed == AuthTokens(
            accessToken: "new-access",
            refreshToken: "new-refresh",
            accessTokenExpiry: Self.now.addingTimeInterval(300)))
    }

    @Test func invalidGrant_isRejected() async throws {
        let client = try client(FakeFormRunner(
            status: 400, body: #"{"error":"invalid_grant","error_description":"Token is not active"}"#))

        await #expect(throws: RenewalError.rejected) { try await client.renew(tokens) }
    }

    @Test(arguments: [
        (400, #"{"error":"invalid_client"}"#),
        (404, "<html>Not found</html>"),
        (401, #"{"error":"invalid_grant"}"#)
    ])
    func otherClientErrors_areFailed(status: Int, body: String) async throws {
        let client = try client(FakeFormRunner(status: status, body: body))

        await #expect(throws: RenewalError.failed) { try await client.renew(tokens) }
    }

    @Test(arguments: [429, 500, 503])
    func busyOrDown_isUnavailable(status: Int) async throws {
        let client = try client(FakeFormRunner(status: status, body: ""))

        await #expect(throws: RenewalError.unavailable) { try await client.renew(tokens) }
    }

    @Test(arguments: [URLError.Code.timedOut, .cannotConnectToHost])
    func timedOutOrUnreachable_isUnavailable(code: URLError.Code) async throws {
        let client = try client(FakeFormRunner(failure: URLError(code)))

        await #expect(throws: RenewalError.unavailable) { try await client.renew(tokens) }
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .networkConnectionLost])
    func noNetwork_isOffline(code: URLError.Code) async throws {
        let client = try client(FakeFormRunner(failure: URLError(code)))

        await #expect(throws: RenewalError.offline) { try await client.renew(tokens) }
    }

    @Test func otherTransportFailure_isFailed() async throws {
        let client = try client(FakeFormRunner(failure: URLError(.badServerResponse)))

        await #expect(throws: RenewalError.failed) { try await client.renew(tokens) }
    }

    @Test(arguments: [#"{"access_token":"new-access","expires_in":300}"#, "not json"])
    func malformedReply_isFailed_notRejected(body: String) async throws {
        let client = try client(FakeFormRunner(status: 200, body: body))

        await #expect(throws: RenewalError.failed) { try await client.renew(tokens) }
    }

    /// Keycloak answers 204. The revocation endpoint would end the account's sign-ins on its other devices too.
    @Test(arguments: [200, 204])
    func end_postsTheRefreshToken_toTheLogoutEndpoint(status: Int) async throws {
        let runner = FakeFormRunner(status: status, body: "")

        try await client(runner).end(tokens)

        #expect(await runner.requests.count == 1)
        let request = try #require(await runner.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString
            == "https://id.example.com/realms/cloak/protocol/openid-connect/logout")
        #expect(request.timeoutInterval == 10)
        #expect(try form(request) == [
            "client_id": "cloak-ios",
            "refresh_token": "ref+resh&token=1"
        ])
    }

    @Test func end_whenKeycloakIsDown_isUnavailable() async throws {
        let client = try client(FakeFormRunner(status: 503, body: ""))

        await #expect(throws: RenewalError.unavailable) { try await client.end(tokens) }
    }

    @Test func end_withNoNetwork_isOffline() async throws {
        let client = try client(FakeFormRunner(failure: URLError(.notConnectedToInternet)))

        await #expect(throws: RenewalError.offline) { try await client.end(tokens) }
    }

    @Test func subject_isTheAccessTokensSub() {
        let payload = Data(#"{"sub":"user-1"}"#.utf8).base64EncodedString()
        let tokens = AuthTokens(
            accessToken: "header.\(payload).signature", refreshToken: "r", accessTokenExpiry: Self.now)

        #expect(tokens.subject == "user-1")
    }

    @Test func logKind_namesTheRenewalCase() {
        #expect(Log.kind(of: RenewalError.offline) == "renewal case=offline")
    }
}

private actor FakeFormRunner: HTTPFormRunner {
    private(set) var requests: [URLRequest] = []
    private let reply: Result<(body: Data, status: Int), URLError>

    init(status: Int, body: String) {
        reply = .success((Data(body.utf8), status))
    }

    init(failure: URLError) {
        reply = .failure(failure)
    }

    func post(_ request: URLRequest) async throws -> (body: Data, status: Int) {
        requests.append(request)
        return try reply.get()
    }
}
