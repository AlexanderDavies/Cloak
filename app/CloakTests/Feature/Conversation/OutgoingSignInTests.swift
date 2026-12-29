import Foundation
import Testing
@testable import Cloak

private typealias Scenario = OutgoingScenario

/// Keys can only be fetched while the user is signed in. Without that a message waits; it has not failed.
@Suite(.timeLimit(.minutes(1))) @MainActor struct OutgoingSignInTests {
    private let server = HeldKeyServer()

    /// "m1" to Bob, whose keys are being fetched.
    private func fetching(sessions: any SessionEstablishing = CountingSessions(exists: false)) async throws
        -> (test: Scenario, id: String) {
        let test = try Scenario(keys: .init(crypto: ReadableCrypto(), bundles: server, sessions: sessions))
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await server.fetches.wait(for: 1)
        return (test, id)
    }

    /// Answers the fetch under way, and returns once its try has ended.
    private func end(_ test: Scenario, with error: RenewalError = .rejected) async {
        let attempt = test.queue.currentTry(to: "bob")
        server.answer(with: error)
        await attempt?.value
    }

    // MARK: - Waiting

    @Test func signInEnded_waitsWithoutATry_andGoesOnAfterSigningIn() async throws {
        let (test, id) = try await fetching()
        await end(test, with: .unavailable)
        #expect(try test.tries(id) == 1)
        await test.waitUntilAsleep()
        test.clock.advance(by: .seconds(10))
        await server.fetches.wait(for: 2)
        let checks = test.link.checks.count

        await end(test)

        #expect(test.queue.state(of: id) == .waiting)
        #expect(test.reports == ["m1 sending", "m1 waiting"])
        #expect(try test.tries(id) == 1)
        #expect(test.link.checks.count == checks)
        // Nothing but signing in again leads to another fetch.
        await test.waitUntilAsleep(1)
        test.clock.advance(by: .seconds(60))
        try test.add("m2")
        try test.queue.resume()
        #expect(test.queue.currentTry(to: "bob") == nil)

        test.queue.signedInAgain()
        #expect(test.queue.state(of: id) == .sending)
        await server.fetches.wait(for: 3)
        server.answer()
        await test.wait(for: "m2 sent")
        #expect(test.sentTexts == ["m1", "m2"])
    }

    /// The tokens themselves refuse, as when nobody is signed in.
    @Test func nobodySignedIn_asksOnce() async throws {
        let tokens = FakeAccessTokens(failure: .rejected, expired: true)
        let test = try Scenario(
            keys: .init(crypto: ReadableCrypto(), bundles: server, sessions: CountingSessions(exists: false)),
            tokens: tokens)
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await test.wait(for: "m1 waiting")

        #expect(try test.tries(id) == 0)
        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(await tokens.calls == 1)
        #expect(server.fetches.isEmpty)
    }

    @Test func signInEnded_whileReplacingKeys_waitsToo() async throws {
        let test = try Scenario(keys: .init(
            crypto: ReadableCrypto(), bundles: server, sessions: SessionsWith(contacts: ["bob"])))
        test.link.answer = { [server] _ in server.fetches.count < 2 ? .recipientKeysChanged : .accepted }
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await server.fetches.wait(for: 1)

        await end(test)
        #expect(test.queue.state(of: id) == .waiting)
        #expect(try test.tries(id) == 0)
        #expect(test.queue.currentTry(to: "bob") == nil)

        test.queue.signedInAgain()
        await server.fetches.wait(for: 2)
        server.answer()
        await test.wait(for: "m1 sent")
        #expect(test.keysReplaced == ["bob"])
    }

    /// It proves a valid sign-in.
    @Test func newConnection_endsTheWait() async throws {
        let (test, id) = try await fetching()
        await end(test)

        test.queue.connectionLost(.lost)
        test.queue.connectionOpened()

        #expect(test.queue.state(of: id) == .sending)
        await server.fetches.wait(for: 2)
        server.answer()
        await test.wait(for: "m1 sent")
    }

    @Test func waiting24Hours_isNotSent_andTheNextLooksForItself() async throws {
        let (test, id) = try await fetching()
        await end(test)
        await test.waitUntilAsleep(1)
        test.clock.advance(by: .seconds(60))
        try test.add("m2")

        test.clock.advance(by: .seconds(24 * 60 * 60 - 60))
        await test.wait(for: "m1 failed")

        #expect(test.status(id) == .failed)
        await server.fetches.wait(for: 2)
        await end(test)
        #expect(test.reports.last == "m2 waiting")
        #expect(test.queue.currentTry(to: "bob") == nil)
    }

    @Test func contactWithASession_isNotHeldBack() async throws {
        let (test, id) = try await fetching(sessions: SessionsWith(contacts: ["carol"]))
        await end(test)

        try test.add("m2", to: "carol")
        await test.wait(for: "m2 sent")

        #expect(test.sentTexts == ["m2"])
        #expect(test.queue.state(of: id) == .waiting)
    }

    // MARK: - Leaving

    @Test func finishTries_doesNotWaitForTheSignIn() async throws {
        let (test, id) = try await fetching()
        await end(test)

        await test.queue.finishTries()
        await test.background.ended.wait(for: 1)
        #expect(test.background.started.count == 1)

        // Signed in on the way out: it goes on when the user is back.
        test.queue.signedInAgain()
        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.queue.state(of: id) == .waiting)
        try test.queue.resume()
        await server.fetches.wait(for: 2)
        server.answer()
        await test.wait(for: "m1 sent")
    }

    // MARK: - Signing in during a fetch

    @Test func signedInDuringAFetch_itsRejectionIsTriedAgainOnceAtOnce() async throws {
        let (test, id) = try await fetching()

        test.queue.signedInAgain()
        #expect(server.fetches.count == 1)
        await end(test)
        #expect(test.queue.state(of: id) == .sending)
        await server.fetches.wait(for: 2)
        #expect(try test.tries(id) == 0)

        // This one began with the new sign-in.
        await end(test)
        #expect(test.queue.state(of: id) == .waiting)
        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(server.fetches.count == 2)
    }

    /// The rejection belongs to an earlier connection's try.
    @Test func rejectedAfterANewConnection_changesNothing() async throws {
        let (test, id) = try await fetching()
        let earlier = test.queue.currentTry(to: "bob")
        test.queue.connectionOpened()
        await server.fetches.wait(for: 2)

        server.answer(with: RenewalError.rejected)
        await earlier?.value

        #expect(test.queue.state(of: id) == .sending)
        server.answer()
        await test.wait(for: "m1 sent")
        #expect(server.fetches.count == 2)
    }

    // MARK: - Other failures

    @Test(arguments: [RenewalError.offline, .unavailable, .failed], [true, false])
    func otherFailedRenewal_countsOnAWorkingConnection(error: RenewalError, isAlive: Bool) async throws {
        let (test, id) = try await fetching()
        test.link.isAlive = isAlive

        await end(test, with: error)

        #expect(test.link.checks.count == 1)
        #expect(try test.tries(id) == (isAlive ? 1 : 0))
        #expect(test.queue.state(of: id) == (isAlive ? .sending : .waiting))
    }
}

/// There is a session with these contacts only, for the key that ``ReadableCrypto`` names.
private struct SessionsWith: SessionEstablishing {
    let contacts: Set<String>

    func establishOutbound(with bundle: RemotePreKeyBundle, recipientSub: String) throws {}
    func replaceSession(with bundle: RemotePreKeyBundle, recipientSub: String) throws {}
    func storedKey(recipientSub: String, deviceId: UInt32) throws -> Data? { Data() }
    func hasSession(recipientSub: String, deviceId: UInt32) -> Bool { contacts.contains(recipientSub) }
}
