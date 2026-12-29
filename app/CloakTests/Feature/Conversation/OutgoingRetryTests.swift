import Foundation
import Testing
@testable import Cloak

private typealias Scenario = OutgoingScenario

@Suite(.timeLimit(.minutes(1))) @MainActor struct OutgoingRetryTests {
    // MARK: - Failed tries

    @Test("spec:messaging/missing-receipt-is-tried-again")
    func noReceiptIn10Seconds_sendsAgainWithTheSameId() async throws {
        let test = try Scenario()
        let id = try await test.addUnanswered()

        test.clock.advance(by: .milliseconds(9_999))
        #expect(test.clock.sleeping == 2)
        test.link.answer = { _ in .accepted }
        test.clock.advance(by: .milliseconds(1))
        await test.wait(for: "m1 sent")

        #expect(test.link.sent.map(\.messageId) == [id, id])
        #expect(test.link.times == [.zero, .seconds(10)])
        #expect(test.link.checks.count == 1)
        #expect(test.reports == ["m1 sending", "m1 sent"])
    }

    @Test("spec:messaging/fifth-failure-marks-it-not-sent")
    func fifthFailure_isNotSent_andTheNextGoesOut() async throws {
        let test = try Scenario()
        let id = try await test.addUnanswered()
        try test.add("m2")
        await test.pass(untilWrites: 5)
        #expect(test.link.times == [0, 10, 22, 38, 60].map { .seconds($0) })
        #expect(try test.tries(id) == 4)
        #expect(test.queue.state(of: id) == .sending)

        test.link.answer = { _ in .accepted }
        test.clock.advance(by: .seconds(10))
        await test.wait(for: "m2 sent")

        #expect(test.sentTexts == ["m1", "m1", "m1", "m1", "m1", "m2"])
        #expect(test.status(id) == .failed)
        #expect(test.reports.suffix(3) == ["m1 failed", "m2 sending", "m2 sent"])
    }

    /// Killed after the fifth failure was counted and before its outcome was saved.
    @Test func fiveTriesUsedBeforeARelaunch_isNotSent() async throws {
        let before = try Scenario()
        let id = try before.add("m1")
        for _ in 1...5 { _ = try before.store.recordTry(messageId: id) }
        before.queue.end()

        let test = try Scenario(store: before.store)
        try test.queue.resume()
        test.queue.connectionOpened()

        #expect(test.reports.last == "m1 failed")
        #expect(test.queue.currentTry(to: "bob") == nil)
    }

    @Test("spec:messaging/lost-connection-is-not-a-try", arguments: [true, false])
    func missedReceipt_onALostConnection_isNoTry(isReported: Bool) async throws {
        let test = try Scenario()
        let id = try await test.addUnanswered()

        test.link.isAlive = false
        test.link.holds = true
        test.clock.advance(by: .seconds(10))
        await test.link.checks.wait(for: 1)
        if isReported { test.queue.connectionLost(.lost) }
        test.link.release()
        await test.wait(for: "m1 waiting")
        #expect(try test.tries(id) == 0)
        #expect(test.queue.currentTry(to: "bob") == nil)

        test.link.holds = false
        test.link.answer = { _ in .accepted }
        test.queue.connectionOpened()
        await test.wait(for: "m1 sent")
        #expect(test.link.times == [.zero, .seconds(10)])
    }

    @Test("spec:messaging/server-closing-the-connection-is-a-try")
    func serverClosesOnAMessage_countsAsATry() async throws {
        let test = try Scenario()
        let id = try await test.addUnanswered()

        test.queue.connectionLost(.closedByServer)
        #expect(try test.tries(id) == 1)
        #expect(test.queue.state(of: id) == .waiting)

        // The next try keeps its distance, although the connection is back before.
        test.queue.connectionOpened()
        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.queue.state(of: id) == .sending)
        await test.pass(untilWrites: 2)
        #expect(test.link.times == [.zero, .seconds(10)])
        test.queue.connectionLost(.lost)
        #expect(try test.tries(id) == 1)
    }

    @Test func serverCloses_beforeTheMessageWasWritten_isNoTry() async throws {
        let server = HeldKeyServer()
        let test = try Scenario(keys: .init(
            crypto: ReadableCrypto(), bundles: server, sessions: CountingSessions(exists: false)))
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await server.fetches.wait(for: 1)

        test.queue.connectionLost(.closedByServer)

        #expect(try test.tries(id) == 0)
    }

    /// One failure, however many signs of it there are.
    @Test func serverCloses_duringTheCheck_countsOnce() async throws {
        let test = try Scenario()
        let id = try await test.addUnanswered()
        let attempt = test.queue.currentTry(to: "bob")
        test.link.holds = true
        test.clock.advance(by: .seconds(10))
        await test.link.checks.wait(for: 1)

        test.queue.connectionLost(.closedByServer)
        test.link.release()
        await attempt?.value

        #expect(try test.tries(id) == 1)
    }

    @Test(arguments: [true, false])
    func writeFails_isATryOnlyOnAWorkingConnection(isAlive: Bool) async throws {
        let test = try Scenario()
        test.link.failsSends = true
        test.link.isAlive = isAlive
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await test.queue.currentTry(to: "bob")?.value

        #expect(try test.tries(id) == (isAlive ? 1 : 0))
        #expect(test.queue.state(of: id) == (isAlive ? .sending : .waiting))
    }

    @Test func encryptionFails_isAFailedTry() async throws {
        let test = try Scenario(keys: .init(
            crypto: BrokenCrypto(), bundles: UnreachableBundleClient(), sessions: CountingSessions(exists: true)))
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await test.queue.currentTry(to: "bob")?.value

        #expect(try test.tries(id) == 1)
        #expect(test.link.writes.isEmpty)
    }

    // MARK: - A server that cannot store

    /// What the server does once it can store again.
    enum Recovery: CaseIterable { case accepts, givesNoReceipt }

    @Test("spec:messaging/server-that-cannot-store-uses-no-tries", arguments: Recovery.allCases)
    func serverCannotStore_messageWaits_andUsesNoTry(recovery: Recovery) async throws {
        let test = try MessagingScenario(then: { ScriptedTransport(receipt: nil) })
        await test.open()
        let ids = [try test.add("m1"), try test.add("m2", to: "carol")]
        // More connections than there are tries.
        let delays = [1, 2, 4, 8, 16, 30, 30]

        for (number, seconds) in delays.enumerated() {
            await test.transport(number).writes.wait(for: 2)
            test.transport(number).close(code: 4503)
            await test.wait { test.connection.state == .closed }
            #expect(ids.map { test.queue.state(of: $0) } == [.waiting, .waiting])
            #expect(try test.store.stored.queued().map(\.tries) == [0, 0])
            await test.pass(.seconds(seconds))
            await test.waitUntilOpen()
        }
        let last = test.transport(delays.count)
        await last.writes.wait(for: 2)
        #expect(Set(last.sent.map(\.messageId)) == Set(ids))

        switch recovery {
        case .accepts:
            ids.forEach { last.answer($0, .accepted) }
            await test.wait { ids.allSatisfy { test.store.message($0)?.status == .sent } }
        case .givesNoReceipt:
            await test.pass(until: { ids.allSatisfy { test.store.message($0)?.status == .failed } })
            // All five tries were left.
            #expect(ids.map { id in last.sent.filter { $0.messageId == id }.count } == [5, 5])
        }
    }

    @Test func serverCannotStore_for24Hours_isNotSent() async throws {
        let test = try MessagingScenario(then: { ScriptedTransport(receipt: nil) })
        await test.open()
        let id = try test.add("m1")
        await test.transport(0).writes.wait(for: 1)
        test.transport(0).close(code: 4503)
        await test.wait { test.connection.state == .closed }
        #expect(test.queue.state(of: id) == .waiting)
        #expect(try test.store.stored.queued().map(\.tries) == [0])

        await test.pass(.seconds(24 * 60 * 60))

        await test.wait { test.store.message(id)?.status == .failed }
        #expect(test.transports.dropFirst().allSatisfy { $0.sent.isEmpty })
    }

    // MARK: - Late answers

    @Test("spec:message-history/late-refusal-leaves-the-message-not-sent",
          arguments: [MessageReceipt.Outcome.recipientKeysChanged, .rejected])
    func lateRefusal_changesNothing(outcome: MessageReceipt.Outcome) async throws {
        let test = try Scenario()
        let id = try await test.addUnanswered()
        test.clockShift = 25 * 60 * 60
        try test.queue.resume()
        #expect(test.status(id) == .failed)

        test.queue.handle(MessageReceipt(messageId: id, outcome: outcome))

        #expect(test.status(id) == .failed)
        #expect(test.reports.last == "m1 failed")
        #expect(test.queue.currentTry(to: "bob") == nil)
    }

    enum Late: CaseIterable { case betweenTries, inTheNextTry, whenNotSent, afterTryAgain }

    @Test("spec:message-history/late-acceptance-corrects-an-unsent-message", arguments: Late.allCases)
    func lateAcceptance_isSent_andStopsTries(late: Late) async throws {
        let test = try Scenario()
        let id = try await test.addUnanswered()
        switch late {
        case .betweenTries:
            await test.pass(untilWrites: 2)
            test.clock.advance(by: .seconds(10))
            await test.link.checks.wait(for: 2)
            await test.waitUntilAsleep()
            #expect(test.queue.currentTry(to: "bob") == nil)
        case .inTheNextTry:
            await test.pass(untilWrites: 2)
        case .whenNotSent, .afterTryAgain:
            test.clockShift = 25 * 60 * 60
            try test.queue.resume()
            #expect(test.status(id) == .failed)
        }
        if late == .afterTryAgain {
            try test.queue.tryAgain(id)
            await test.link.writes.wait(for: 2)
        }
        let attempt = test.queue.currentTry(to: "bob")
        let writes = test.link.writes.count

        test.queue.handle(MessageReceipt(messageId: id, outcome: .accepted))
        await attempt?.value

        #expect(test.status(id) == .sent)
        #expect(test.reports.last == "m1 sent")
        #expect(test.queue.state(of: id) == nil)
        // Only the 24 hours are left.
        await test.waitUntilAsleep(1)
        test.clock.advance(by: .seconds(60))
        await settle()
        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.link.writes.count == writes)
        // The other try's.
        let reports = test.reports
        test.queue.handle(MessageReceipt(messageId: id, outcome: .accepted))
        test.queue.handle(MessageReceipt(messageId: id, outcome: .recipientKeysChanged))
        #expect(test.reports == reports)
    }

    // MARK: - Rejected

    @Test("spec:messaging/rejected-message-offers-no-new-try")
    func rejected_isNotSentAtOnce_withoutTryAgain() async throws {
        let test = try Scenario()
        test.link.answer = { _ in .rejected }
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await test.wait(for: "m1 rejected")
        #expect(test.link.times == [.zero])

        try test.queue.tryAgain(id)

        #expect(test.queue.state(of: id) == nil)
        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.reports == ["m1 sending", "m1 rejected"])
    }

    @Test("spec:message-history/rejected-message-is-marked-not-sent")
    func rejected_isStoredAsRejected() async throws {
        let test = try Scenario()
        test.link.answer = { $0.content?.text == "m1" ? .rejected : .accepted }
        test.queue.connectionOpened()
        let id = try test.add("m1")
        try test.add("m2")
        await test.wait(for: "m2 sent")

        #expect(test.status(id) == .rejected)
    }

    @Test func tooLongStoredText_isRejected() async throws {
        let test = try Scenario()
        let id = try test.add(String(repeating: "a", count: MessageContent.maximumSize))
        try test.add("m2")
        test.queue.connectionOpened()
        await test.wait(for: "m2 sent")

        #expect(test.status(id) == .rejected)
        #expect(test.sentTexts == ["m2"])
    }
}

private struct BrokenCrypto: MessageCrypting {
    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        throw MessageCryptoError.recipientKeyMissing
    }
}
