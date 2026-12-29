import Foundation
import Testing
@testable import Cloak

private typealias Scenario = OutgoingScenario

@Suite(.timeLimit(.minutes(1))) @MainActor struct OutgoingQueueTests {
    // MARK: - Waiting and sending

    @Test("spec:messaging/offline-message-waits")
    func noConnection_messageWaits_thenIsSent() async throws {
        let test = try Scenario()
        let id = try test.add("m1")
        #expect(test.queue.state(of: id) == .waiting)
        #expect(test.queue.currentTry(to: "bob") == nil)

        test.queue.connectionOpened()
        #expect(test.queue.state(of: id) == .sending)
        await test.wait(for: "m1 sent")

        #expect(test.reports == ["m1 waiting", "m1 sending", "m1 sent"])
        #expect(test.link.sent.map(\.messageId) == [id])
    }

    @Test("spec:messaging/waiting-uses-no-tries")
    func manyFailedConnects_useNoTries() async throws {
        let line = ServerConnectionScenario((1...5).map { _ in ScriptedTransport(failures: 1) })
        let test = try Scenario(connection: line.connection)
        line.connection.onOpen = { test.queue.connectionOpened() }
        line.connection.onLoss = { test.queue.connectionLost($0) }
        line.connection.onFrame = { if case let .receipt(receipt) = $0 { test.queue.handle(receipt) } }
        let id = try test.add("m1")
        line.connection.start()
        for (number, seconds) in [1, 2, 4, 8, 16].enumerated() {
            await line.clock.sleeps.wait(for: number + 2)
            #expect(try test.tries(id) == 0)
            #expect(test.queue.state(of: id) == .waiting)
            #expect(await line.expectAttempt(after: .seconds(seconds)))
        }
        await test.wait(for: "m1 sent")

        #expect(line.transport(5).sent.map(\.messageId) == [id])
    }

    @Test("spec:message-history/accepted-message-is-marked-sent")
    func accepted_isSent() async throws {
        let test = try Scenario()
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await test.wait(for: "m1 sent")

        #expect(test.status(id) == .sent)
        #expect(test.queue.state(of: id) == nil)
        #expect(test.queue.currentTry(to: "bob") == nil)
    }

    @Test(arguments: [true, false])
    func receiptBeforeTheWriteReturns_isSentOnce(writeFails: Bool) async throws {
        let test = try Scenario()
        test.link.holds = true
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await test.link.writes.wait(for: 1)
        let attempt = test.queue.currentTry(to: "bob")

        test.queue.handle(MessageReceipt(messageId: id, outcome: .accepted))
        test.link.failsSends = writeFails
        test.link.answer = { _ in nil }
        test.link.release()
        await attempt?.value

        #expect(test.status(id) == .sent)
        #expect(test.link.checks.isEmpty)
        #expect(test.reports == ["m1 sending", "m1 sent"])
        #expect(test.link.writes.count == 1)
    }

    // MARK: - Order

    @Test("spec:messaging/quick-messages-keep-their-order", arguments: [true, false])
    func quickMessages_areSentInOrder(isKnown: Bool) async throws {
        let server = HeldKeyServer()
        let sessions = CountingSessions(exists: isKnown)
        let test = try Scenario(keys: .init(crypto: ReadableCrypto(), bundles: server, sessions: sessions))
        test.queue.connectionOpened()
        for text in ["m1", "m2", "m3"] { try test.add(text) }
        if !isKnown {
            await server.fetches.wait(for: 1)
            server.answer()
        }
        await test.wait(for: "m3 sent")

        #expect(test.sentTexts == ["m1", "m2", "m3"])
        #expect(server.fetches.count == (isKnown ? 0 : 1))
        #expect(sessions.established == (isKnown ? 0 : 1))
    }

    @Test func nextMessage_waitsForTheReceiptOfTheOneBefore() async throws {
        let test = try Scenario()
        test.link.answer = { _ in nil }
        test.queue.connectionOpened()
        let first = try test.add("m1")
        let second = try test.add("m2")
        await test.waitUntilAsleep()

        #expect(test.sentTexts == ["m1"])
        #expect(test.queue.state(of: second) == .waiting)
        test.queue.handle(MessageReceipt(messageId: first, outcome: .accepted))
        await test.link.writes.wait(for: 2)
        #expect(test.sentTexts == ["m1", "m2"])
    }

    @Test("spec:messaging/other-contacts-do-not-wait")
    func retryForOneContact_doesNotHoldAnother() async throws {
        let test = try Scenario()
        test.link.answer = { $0.toSub == "bob" ? nil : .accepted }
        test.queue.connectionOpened()
        try test.add("to bob")
        await test.waitUntilAsleep()

        try test.add("to carol", to: "carol")
        await test.wait(for: "to carol sent")

        await test.pass(untilWrites: 3)
        test.clock.advance(by: .seconds(10))
        await test.link.checks.wait(for: 2)
        await test.waitUntilAsleep()
        // Between two tries.
        #expect(test.queue.currentTry(to: "bob") == nil)
        try test.add("to carol too", to: "carol")
        await test.wait(for: "to carol too sent")
        #expect(test.sentTexts == ["to bob", "to carol", "to bob", "to carol too"])
    }

    // MARK: - Relaunching

    @Test("spec:messaging/queue-survives-a-relaunch")
    func relaunch_sendsWaitingMessagesInOrder() async throws {
        let before = try Scenario()
        before.link.answer = { _ in nil }
        before.queue.connectionOpened()
        let ids = try ["m1", "m2", "m3"].map { try before.add($0) }
        await before.waitUntilAsleep()
        #expect(before.sentTexts == ["m1"])
        before.queue.end()

        let test = try Scenario(store: before.store)
        try test.queue.resume()
        #expect(test.reports == ["m1 waiting", "m2 waiting", "m3 waiting"])
        test.queue.connectionOpened()
        await test.wait(for: "m3 sent")

        #expect(test.link.sent.map(\.messageId) == ids)
    }

    /// Older builds wrote ids in capitals; the server may answer in lower case.
    @Test func idInCapitals_isAnsweredInLowerCase() async throws {
        let test = try Scenario()
        try test.store.stored.enqueue(StoredMessage(
            messageId: "ID-1", conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob", isMine: true,
            sentAt: Scenario.start, body: "m1", status: .sending))
        test.link.answer = { _ in nil }
        try test.queue.resume()
        test.queue.connectionOpened()
        await test.waitUntilAsleep()

        test.queue.handle(MessageReceipt(messageId: "id-1", outcome: .accepted))

        #expect(test.status("ID-1") == .sent)
        #expect(test.queue.state(of: "id-1") == nil)
        #expect(test.reports.last == "m1 sent")
    }

    @Test func resumedTwice_queuesOnce() async throws {
        let test = try Scenario()
        try test.add("m1")
        try test.queue.resume()
        try test.queue.resume()
        test.queue.connectionOpened()
        try test.add("m2")
        await test.wait(for: "m2 sent")

        #expect(test.sentTexts == ["m1", "m2"])
    }

    // MARK: - Leaving the app

    @Test func finishTries_waitsForTheAnswer_andStartsNoMore() async throws {
        let test = try Scenario()
        test.link.answer = { _ in nil }
        test.queue.connectionOpened()
        let first = try test.add("m1")
        let second = try test.add("m2")
        await test.waitUntilAsleep()
        let finished = EventCount()
        let finishing = Task {
            await test.queue.finishTries()
            finished.record()
        }
        await settle()
        #expect(finished.isEmpty)

        test.queue.handle(MessageReceipt(messageId: first, outcome: .accepted))
        await finishing.value

        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.queue.state(of: second) == .waiting)
        // Opening is not coming back to the front.
        test.queue.connectionOpened()
        #expect(test.queue.currentTry(to: "bob") == nil)
        test.link.answer = { _ in .accepted }
        try test.queue.resume()
        await test.wait(for: "m2 sent")
    }

    @Test func finishTries_missedReceipt_isAnAnswerToo() async throws {
        let test = try Scenario()
        test.link.answer = { _ in nil }
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await test.waitUntilAsleep()
        let finishing = Task { await test.queue.finishTries() }
        await settle()

        test.clock.advance(by: .seconds(10))
        await finishing.value

        #expect(try test.tries(id) == 1)
        #expect(test.queue.state(of: id) == .waiting)
        await test.waitUntilAsleep(1)
        await settle()
        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.link.writes.count == 1)
    }

    @Test func finishTries_nothingTried_returnsAtOnce() async throws {
        let test = try Scenario()
        try test.add("m1")
        await test.queue.finishTries()
        #expect(test.link.writes.isEmpty)
    }

    /// Back in front: the tries go on, and whoever waited is not kept.
    @Test func resumedWhileFinishing_finishTriesReturns() async throws {
        let test = try Scenario()
        test.link.answer = { _ in nil }
        test.queue.connectionOpened()
        try test.add("m1")
        await test.waitUntilAsleep()
        let finishing = Task { await test.queue.finishTries() }
        await settle()

        try test.queue.resume()
        await finishing.value

        #expect(test.queue.currentTry(to: "bob") != nil)
    }

    @Test func aTry_holdsBackgroundTimeUntilItsAnswer() async throws {
        let test = try Scenario()
        test.link.answer = { _ in nil }
        let id = try test.add("m1")
        #expect(test.background.started.isEmpty)
        test.queue.connectionOpened()
        await test.background.started.wait(for: 1)
        await test.waitUntilAsleep()
        #expect(test.background.ended.isEmpty)

        test.queue.handle(MessageReceipt(messageId: id, outcome: .accepted))
        await test.background.ended.wait(for: 1)

        try test.add("m2")
        await test.background.started.wait(for: 2)
    }
}
