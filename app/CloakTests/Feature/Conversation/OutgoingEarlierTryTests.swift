import Foundation
import Testing
@testable import Cloak

private typealias Scenario = OutgoingScenario

/// What belongs to an earlier try or connection must not act on a later one.
@Suite(.timeLimit(.minutes(1))) @MainActor struct OutgoingEarlierTryTests {
    /// It gets its answer once the message is being tried over a new connection.
    @Test(arguments: [true, false])
    func fetchOfAnEarlierConnection_isNotUsed(fails: Bool) async throws {
        let server = HeldKeyServer()
        let sessions = CountingSessions(exists: false)
        let test = try Scenario(keys: .init(crypto: ReadableCrypto(), bundles: server, sessions: sessions))
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await server.fetches.wait(for: 1)
        let earlier = test.queue.currentTry(to: "bob")
        test.queue.connectionLost(.lost)
        test.queue.connectionOpened()
        await server.fetches.wait(for: 2)

        server.answer(with: fails ? URLError(.timedOut) : nil)
        await earlier?.value
        await settle()
        #expect(sessions.established == 0)
        #expect(test.link.writes.isEmpty)
        #expect(try test.tries(id) == 0)

        server.answer()
        await test.wait(for: "m1 sent")
        #expect(sessions.established == 1)
        #expect(server.fetches.count == 2)
        #expect(test.sentTexts == ["m1"])
    }

    /// The end of the first fetch must not hide the second from the loss of its connection.
    @Test func connectionLostAgain_theSecondFetchIsNotUsedEither() async throws {
        let server = HeldKeyServer()
        let sessions = CountingSessions(exists: false)
        let test = try Scenario(keys: .init(crypto: ReadableCrypto(), bundles: server, sessions: sessions))
        test.queue.connectionOpened()
        try test.add("m1")
        for number in 1...2 {
            await server.fetches.wait(for: number)
            let earlier = test.queue.currentTry(to: "bob")
            test.queue.connectionLost(.lost)
            test.queue.connectionOpened()
            await server.fetches.wait(for: number + 1)
            server.answer()
            await earlier?.value
            #expect(sessions.established == 0)
        }
        // The first fetch ended while the second was under way, and the second one's connection was lost after that.
        server.answer()
        await test.wait(for: "m1 sent")
        #expect(sessions.established == 1)
    }

    /// The first receipt is the first try's, too late for it. It says nothing about the second.
    @Test func refusalOfAnEarlierTry_isNotTheLaterOnes() async throws {
        let test = try Scenario()
        let id = try await test.addUnanswered()
        await test.pass(untilWrites: 2)

        test.queue.handle(MessageReceipt(messageId: id, outcome: .rejected))
        #expect(test.status(id) == .sending)
        test.queue.handle(MessageReceipt(messageId: id, outcome: .rejected))
        #expect(test.status(id) == .rejected)
    }

    /// Receipts come only on the connection that the message was sent on.
    @Test func refusalOnANewConnection_isTheNewTrys() async throws {
        let test = try Scenario()
        let id = try await test.addUnanswered()
        test.queue.connectionLost(.lost)
        test.queue.connectionOpened()
        await test.link.writes.wait(for: 2)

        test.queue.handle(MessageReceipt(messageId: id, outcome: .rejected))

        #expect(test.status(id) == .rejected)
    }

    /// Abandoned before its task had a turn.
    @Test func lostAtOnce_theTryIsNotMade() async throws {
        let test = try Scenario()
        test.queue.connectionOpened()
        try test.add("m1")
        let earlier = test.queue.currentTry(to: "bob")
        test.queue.connectionLost(.lost)

        await earlier?.value

        #expect(test.link.writes.isEmpty)
    }

    /// A write that failed gets no receipt, so the next one is the later try's.
    @Test func refusalAfterAFailedWrite_isTheLaterTrys() async throws {
        let test = try Scenario()
        test.link.failsSends = true
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await test.queue.currentTry(to: "bob")?.value
        test.link.failsSends = false
        test.link.answer = { _ in .rejected }

        await test.waitUntilAsleep()
        test.clock.advance(by: .seconds(10))
        await test.wait(for: "m1 rejected")
        #expect(test.status(id) == .rejected)
    }

    @Test func writeOfAnEarlierConnectionFailsLate_theNewOnesRefusalCounts() async throws {
        let test = try Scenario()
        test.link.holds = true
        test.link.answer = { _ in nil }
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await test.link.writes.wait(for: 1)
        let earlier = test.queue.currentTry(to: "bob")
        test.queue.connectionLost(.lost)
        test.link.holds = false
        test.queue.connectionOpened()
        await test.waitUntilAsleep()

        test.link.failsSends = true
        test.link.release()
        await earlier?.value
        test.queue.handle(MessageReceipt(messageId: id, outcome: .rejected))

        #expect(test.status(id) == .rejected)
        #expect(test.link.checks.isEmpty)
    }

    @Test func receiptTimeOfAnEarlierTry_doesNotEndTheLater() async throws {
        let test = try Scenario()
        _ = try await test.addUnanswered()
        test.clock.advance(by: .seconds(6))
        test.queue.connectionLost(.lost)
        test.queue.connectionOpened()
        await test.link.writes.wait(for: 2)
        await test.waitUntilAsleep()

        test.clock.advance(by: .seconds(6))
        #expect(test.clock.sleeping == 2)
        #expect(test.link.checks.isEmpty)
    }
}
