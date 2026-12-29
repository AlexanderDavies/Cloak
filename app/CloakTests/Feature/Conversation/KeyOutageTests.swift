import Foundation
import Testing
@testable import Cloak

private typealias Scenario = OutgoingScenario

/// The server cannot hand out keys for now and answers 503. The suite itself is in `OutgoingRetryTests.swift`; these
/// are apart to keep it within the length limit.
extension OutgoingRetryTests {
    private static let delays = [1, 2, 4, 8, 16, 30, 30]

    /// Why Alice needs Bob's keys.
    enum KeyNeed: CaseIterable { case firstMessage, changedKeys }

    private func chat(needing need: KeyNeed = .firstMessage) throws -> KeyChangeQueue {
        let chat = try KeyChangeQueue()
        switch need {
        case .firstMessage: try chat.alice.forgetSessions()
        case .changedKeys: try chat.bobReinstalls()
        }
        return chat
    }

    /// Checks that the next fetch comes after `seconds` and no sooner, and returns once it was made. The lane must be
    /// waiting for it already.
    private func expectFetch(
        after seconds: Int, _ fetches: EventCount, _ test: OutgoingScenario,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let made = fetches.count
        await test.waitUntilAsleep()
        test.clock.advance(by: .seconds(seconds) - .milliseconds(1))
        await settle()
        #expect(fetches.count == made, sourceLocation: sourceLocation)
        #expect(test.clock.sleeping == 2, sourceLocation: sourceLocation)
        test.clock.advance(by: .milliseconds(1))
        await fetches.wait(for: made + 1)
    }

    @Test("spec:messaging/keys-the-server-cannot-hand-out-use-no-tries", arguments: KeyNeed.allCases)
    func keysUnavailableForNow_messageWaits_andUsesNoTry(need: KeyNeed) async throws {
        let chat = try chat(needing: need)
        let test = chat.test
        chat.server.failure = 503
        let id = try test.add("m1")
        await chat.server.fetches.wait(for: 1)
        // One refused for the old keys is not written again before there are new ones.
        let writes = need == .changedKeys ? 1 : 0

        for (number, seconds) in Self.delays.enumerated() {
            await test.waitUntilAsleep()
            #expect(test.queue.state(of: id) == .waiting)
            #expect(test.reports.last == "m1 waiting")
            #expect(try test.tries(id) == 0)
            #expect(test.link.writes.count == writes)
            #expect(test.link.checks.isEmpty)
            if number == Self.delays.count - 1 {
                chat.server.failure = nil
                chat.server.withholdsReceipts = true
            }
            await expectFetch(after: seconds, chat.server.fetches, test)
        }

        // All five tries are left.
        await test.pass(untilWrites: writes + 5)
        test.clock.advance(by: .seconds(10))
        await test.wait(for: "m1 failed")
        #expect(test.link.writes.count == writes + 5)
        #expect(chat.server.fetches.count == Self.delays.count + 1)
    }

    @Test func keysAvailableAgain_allWaitingMessagesGoOutInOrder() async throws {
        let chat = try chat(needing: .changedKeys)
        chat.server.failure = 503
        let ids = try ["m1", "m2", "m3"].map { try chat.test.add($0) }
        await chat.server.fetches.wait(for: 1)
        await chat.test.waitUntilAsleep()
        #expect(ids.map { chat.test.queue.state(of: $0) } == [.waiting, .waiting, .waiting])

        chat.server.failure = nil
        await expectFetch(after: 1, chat.server.fetches, chat.test)
        await chat.test.wait(for: "m3 sent")

        #expect(try chat.server.openStored() == ["m1", "m2", "m3"])
        #expect(chat.server.fetches.count == 2)
    }

    /// Any other failure of the server is one of the five, and no success: the waits go on growing.
    @Test func serverErrorBetween503s_isATry() async throws {
        let chat = try chat()
        chat.server.failure = 503
        let id = try chat.test.add("m1")
        await chat.server.fetches.wait(for: 1)
        await chat.test.waitUntilAsleep()

        chat.server.failure = 500
        await expectFetch(after: 1, chat.server.fetches, chat.test)
        await chat.test.waitUntilAsleep()
        #expect(try chat.test.tries(id) == 1)
        #expect(chat.test.queue.state(of: id) == .sending)

        chat.server.failure = 503
        await expectFetch(after: 10, chat.server.fetches, chat.test)
        await expectFetch(after: 2, chat.server.fetches, chat.test)
        #expect(try chat.test.tries(id) == 1)
    }

    @Test func fetchThatSucceeded_startsTheWaitsAgain() async throws {
        let chat = try chat()
        chat.server.failure = 503
        try chat.test.add("m1")
        await chat.server.fetches.wait(for: 1)
        await expectFetch(after: 1, chat.server.fetches, chat.test)
        chat.server.failure = nil
        await expectFetch(after: 2, chat.server.fetches, chat.test)
        await chat.test.wait(for: "m1 sent")

        try chat.bobReinstalls()
        chat.server.failure = 503
        try chat.test.add("m2")
        await chat.server.fetches.wait(for: 4)
        await expectFetch(after: 1, chat.server.fetches, chat.test)
    }

    /// Their message brought the new key, and a session to answer with.
    @Test func contactWritesMeanwhile_isSentWithoutAFetch() async throws {
        let chat = try KeyChangeQueue()
        let bob = try chat.bobReinstalls()
        chat.server.failure = 503
        try chat.test.add("m1")
        await chat.server.fetches.wait(for: 1)
        await chat.test.waitUntilAsleep()

        try bob.establisher.establishOutbound(with: chat.alice.bundle(oneTimePreKey: 1), recipientSub: "alice")
        _ = try chat.alice.decrypt(try bob.encrypt("new phone", to: "alice"), from: "bob")
        chat.test.clock.advance(by: .seconds(1))
        await chat.test.wait(for: "m1 sent")

        #expect(chat.server.fetches.count == 1)
        #expect(try chat.server.openStored() == ["m1"])
    }
}

// MARK: - What ends the wait

extension OutgoingRetryTests {
    /// "m1" to Bob, which waits because his keys are not to be had. Carol's are there.
    private func waitingForKeys(from server: HeldKeyServer) async throws -> (test: OutgoingScenario, id: String) {
        let test = try Scenario(keys: .init(
            crypto: ReadableCrypto(), bundles: server, sessions: SessionsWith(contacts: ["carol"])))
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await answer503(server, test)
        return (test, id)
    }

    /// Answers the fetch under way, and returns once its try has ended.
    private func answer503(_ server: HeldKeyServer, _ test: OutgoingScenario) async {
        let attempt = test.queue.currentTry(to: "bob")
        await server.fetches.wait(for: server.answered + 1)
        server.answer(with: Self.outage)
        await attempt?.value
    }

    private static let outage = HTTPStatusError(status: 503, codes: ["DEPENDENCY_UNAVAILABLE"], traceId: "trace-503")

    /// Whoever looks into it needs the server's code and trace, for each fetch once.
    @Test func eachUnavailableAnswer_isLoggedOnce_withItsCodeAndTrace() async throws {
        let server = HeldKeyServer()
        let start = Date()
        let (test, id) = try await waitingForKeys(from: server)
        await expectFetch(after: 1, server.fetches, test)
        await answer503(server, test)

        let lines = try logged(since: start).filter { $0.contains(id) }
        let line = "Keys unavailable for now messageId=\(id) \(Log.kind(of: Self.outage))"
        #expect(lines == [line, line])
    }

    @Test func otherContacts_doNotWait() async throws {
        let server = HeldKeyServer()
        let (test, id) = try await waitingForKeys(from: server)

        try test.add("m2", to: "carol")
        await test.wait(for: "m2 sent")

        #expect(test.sentTexts == ["m2"])
        #expect(test.queue.state(of: id) == .waiting)
        #expect(server.fetches.count == 1)
    }

    enum Reason: CaseIterable { case newConnection, signedInAgain, tryAgain }

    @Test(arguments: Reason.allCases)
    func newReason_fetchesAtOnce_andOnlyOnce(reason: Reason) async throws {
        let server = HeldKeyServer()
        let test = try Scenario(keys: .init(
            crypto: ReadableCrypto(), bundles: server, sessions: SessionsWith(contacts: [])))
        let failed = try test.add("m0")
        test.clockShift = 24 * 60 * 60
        try test.queue.resume()
        #expect(test.status(failed) == .failed)
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await answer503(server, test)
        #expect(test.queue.state(of: id) == .waiting)

        switch reason {
        case .newConnection:
            test.queue.connectionLost(.lost)
            test.queue.connectionOpened()
        case .signedInAgain: test.queue.signedInAgain()
        case .tryAgain: try test.queue.tryAgain(failed)
        }
        #expect(test.queue.state(of: id) == .sending)
        await server.fetches.wait(for: 2)

        // The wait it cut short is over for good, and the next one is longer.
        await test.waitUntilAsleep(1)
        await answer503(server, test)
        await expectFetch(after: 2, server.fetches, test)
        #expect(server.fetches.count == 3)
        #expect(try test.tries(id) == 0)
    }

    @Test func unavailableFor24Hours_isNotSent() async throws {
        let server = HeldKeyServer()
        let (test, id) = try await waitingForKeys(from: server)
        await test.waitUntilAsleep()

        test.clock.advance(by: .seconds(24 * 60 * 60))
        await test.wait(for: "m1 failed")

        #expect(test.status(id) == .failed)
        #expect(server.fetches.count == 1)
    }

    @Test func expiredDuringTheWait_theNextLooksForItselfAtOnce() async throws {
        let server = HeldKeyServer()
        let (test, id) = try await waitingForKeys(from: server)
        await test.waitUntilAsleep()
        test.clockShift = 60
        let next = try test.add("m2")

        test.clockShift = 24 * 60 * 60
        try test.queue.resume()
        #expect(test.status(id) == .failed)
        #expect(test.queue.state(of: next) == .sending)

        await answer503(server, test)
        #expect(test.queue.state(of: next) == .waiting)
        await expectFetch(after: 2, server.fetches, test)
        #expect(server.fetches.count == 3)
    }

    @Test func leavingTheApp_doesNotWaitForTheKeys() async throws {
        let server = HeldKeyServer()
        let (test, id) = try await waitingForKeys(from: server)

        await test.queue.finishTries()
        await test.background.ended.wait(for: 1)
        await test.waitUntilAsleep()
        test.clock.advance(by: .seconds(1))
        await test.waitUntilAsleep(1)
        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.queue.state(of: id) == .waiting)

        try test.queue.resume()
        await server.fetches.wait(for: 2)
        server.answer()
        await test.wait(for: "m1 sent")
    }

    @Test func signedOut_nothingIsFetchedOrWaitedFor() async throws {
        let server = HeldKeyServer()
        let (test, _) = try await waitingForKeys(from: server)
        await test.waitUntilAsleep()

        test.queue.end()

        #expect(test.clock.sleeping < 1)
        test.clock.advance(by: .seconds(60))
        await settle()
        #expect(server.fetches.count == 1)
    }

    /// Its answer says nothing about the later connection's fetches.
    @Test func unavailableForAnEarlierConnection_startsNoWait() async throws {
        let server = HeldKeyServer()
        let test = try Scenario(keys: .init(
            crypto: ReadableCrypto(), bundles: server, sessions: SessionsWith(contacts: [])))
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await server.fetches.wait(for: 1)
        let earlier = test.queue.currentTry(to: "bob")
        test.queue.connectionOpened()
        await server.fetches.wait(for: 2)

        server.answer(with: HTTPStatusError(status: 503))
        await earlier?.value
        await settle()
        #expect(test.queue.state(of: id) == .sending)
        #expect(test.clock.sleeping == 1)

        await answer503(server, test)
        await expectFetch(after: 1, server.fetches, test)
    }
}
