import Foundation
import Testing
@testable import Cloak

/// A request that fails with the queued errors, then succeeds by returning the token it was given.
private actor ScriptedRequest {
    private var failures: [any Error]
    private(set) var tokens: [String] = []

    init(failures: [any Error]) {
        self.failures = failures
    }

    func run(_ token: String) throws -> String {
        tokens.append(token)
        if !failures.isEmpty { throw failures.removeFirst() }
        return token
    }
}

@Suite struct AuthorizedRequestTests {
    @Test("spec:sign-in-session/refused-request-is-retried-once",
          arguments: [HTTPStatusError(status: 401), UserLookupError.unauthorized] as [any Error])
    func refusedOnce_renewsAndRetries(refusal: any Error) async throws {
        let tokens = FakeAccessTokens()
        let request = ScriptedRequest(failures: [refusal])

        let answer = try await tokens.authorized { try await request.run($0) }

        #expect(answer == "access-new")
        #expect(await request.tokens == ["access-old", "access-new"])
        #expect(await tokens.refused == ["access-old"])
    }

    @Test("spec:sign-in-session/second-refusal-fails-only-the-request")
    func refusedTwice_throws_andStaysSignedIn() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = AuthTokens(accessToken: "access-old", refreshToken: "refresh-old",
                             accessTokenExpiry: now.addingTimeInterval(300))
        let new = AuthTokens(accessToken: "access-new", refreshToken: "refresh-new",
                             accessTokenExpiry: now.addingTimeInterval(300))
        let service = FakeTokenService([.success(new)])
        let store = FakeSignInStore(saved: old)
        let request = ScriptedRequest(failures: [HTTPStatusError(status: 401), HTTPStatusError(status: 401)])

        let endings = try await countEndings(
            of: SignInSession(service: service, store: store, background: FakeBackgroundTime(),
                              canSave: { true }, now: { now })
        ) { session in
            await session.restore(old)
            await #expect(throws: HTTPStatusError(status: 401)) {
                try await session.authorized { try await request.run($0) }
            }
            let token = try await session.token()
            #expect(token == "access-new")
        }

        #expect(await request.tokens == ["access-old", "access-new"])
        #expect(await service.renewals == [old])
        #expect(store.saved == new)
        #expect(endings == 0)
    }

    @Test(arguments: [
        HTTPStatusError(status: 403), HTTPStatusError(status: 503), URLError(.notConnectedToInternet),
        UserLookupError.notFound
    ] as [any Error & Equatable])
    func otherFailures_areNotRetried(failure: any Error & Equatable) async throws {
        try await expectNotRetried(failure)
    }

    private func expectNotRetried(_ failure: some Error & Equatable) async throws {
        let tokens = FakeAccessTokens()
        let request = ScriptedRequest(failures: [failure])

        await #expect(throws: failure) { try await tokens.authorized { try await request.run($0) } }

        #expect(await request.tokens == ["access-old"])
        #expect(await tokens.refused.isEmpty)
    }

    @Test func refused_andRenewalFails_throwsTheRenewalError() async throws {
        let tokens = FakeAccessTokens(failure: .offline)
        let request = ScriptedRequest(failures: [HTTPStatusError(status: 401)])

        await #expect(throws: RenewalError.offline) { try await tokens.authorized { try await request.run($0) } }

        #expect(await request.tokens == ["access-old"])
    }
}
