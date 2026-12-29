import Foundation
import OSLog
import Testing
@testable import Cloak

/// How a round of recovery overlaps with receipts, writes, deadlines and the end of the ``ChatConnection``.
@Suite(.timeLimit(.minutes(1))) @MainActor struct KeyChangeRoundTests {
    enum Moment: CaseIterable { case beforeTheRefusal, duringTheFetch }

    @Test("spec:messaging/refused-after-leaving-the-chat", arguments: Moment.allCases)
    func refusedAfterLeaving_isStillSentAgain(moment: Moment) async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        chat.server.holdsFetches = true
        let sends = try await chat.sendWithoutReceipts("m1")

        if moment == .beforeTheRefusal { chat.connection.leave() }
        await chat.giveReceipts()
        await chat.server.fetches.wait(for: 1)
        if moment == .duringTheFetch { chat.connection.leave() }
        await settle()
        #expect(try chat.storedStatuses() == [.sending])
        #expect(chat.transport.disconnects.isEmpty)
        #expect(chat.background.ended.isEmpty)

        chat.server.releaseFetch()
        await sends[0].value

        #expect(try chat.server.openStored() == ["m1"])
        #expect(try chat.storedStatuses() == [.sent])
        await chat.background.ended.wait(for: 1)
        #expect(chat.transport.disconnects.count == 1)
    }

    /// The new keys are there before the second message has its answer, which can still be a refusal.
    @Test(arguments: [true, false])
    func newKeysBeforeEveryAnswer_nothingIsSentAgainUntilThen(isAnswered: Bool) async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        let sends = try await chat.sendWithoutReceipts("m1", "m2")
        await chat.giveReceipts(1)
        await chat.sessions.replacements.wait(for: 1)
        await settle()
        #expect(chat.writtenIds == ["m1", "m2"])
        #expect(try chat.storedStatuses() == [.sending, .sending])

        if isAnswered { await chat.giveReceipts() } else { chat.clock.advance(by: .seconds(10)) }
        for send in sends { await send.value }

        #expect(try chat.server.openStored() == (isAnswered ? ["m1", "m2"] : ["m1"]))
        #expect(try chat.storedStatuses() == [.sent, isAnswered ? .sent : .failed])
        #expect(chat.server.fetches.count == 1)
    }

    /// The first attempt's time ends with the refusal; the second attempt has 10 seconds of its own.
    @Test func sentAgain_hasItsOwn10Seconds() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        chat.server.holdsFetches = true
        let send = try await chat.sendWithoutReceipts("m1")[0]
        chat.clock.advance(by: .seconds(9))
        await chat.giveReceipts()
        await chat.server.fetches.wait(for: 1)
        chat.clock.advance(by: .seconds(60))
        await settle()
        #expect(try chat.storedStatuses() == [.sending])

        chat.server.withholdsReceipts = true
        chat.server.releaseFetch()
        await chat.clock.sleeps.wait(for: 2)
        chat.clock.advance(by: .milliseconds(9900))
        await settle()
        #expect(chat.clock.sleeping == 1)
        #expect(try chat.storedStatuses() == [.sending])
        chat.clock.advance(by: .milliseconds(100))
        await send.value

        #expect(chat.reports == ["m1 failed"])
        #expect(chat.writtenIds == ["m1", "m1"])
    }

    enum FirstWrite: CaseIterable { case returns, fails }

    /// The first write ends only after the message was refused and sent again: that says nothing about the second.
    @Test(arguments: FirstWrite.allCases)
    func refusedBeforeTheWriteReturns_onlyTheSecondAttemptCounts(firstWrite: FirstWrite) async throws {
        let chat = try KeyChangeScenario(holdsFirstSend: true)
        await chat.open()
        chat.server.withholdsReceipts = true
        let send = try chat.send("m1")
        await chat.transport.writes.wait(for: 1)
        chat.transport.answer("m1", .recipientKeysChanged)
        await chat.clock.sleeps.wait(for: 1)
        #expect(chat.transport.writes.count == 2)

        chat.clock.advance(by: .seconds(4))
        chat.transport.failsSends = firstWrite == .fails
        chat.transport.release()
        await settle()
        await settle()
        #expect(chat.reports.isEmpty)
        #expect(chat.clock.sleeps.count == 1)

        chat.clock.advance(by: .seconds(6))
        await send.value
        #expect(chat.reports == ["m1 failed"])
        #expect(chat.clock.sleeping < 1)
    }

    /// The same, with the first write ending while the new keys are fetched.
    @Test(arguments: FirstWrite.allCases)
    func writeReturningDuringTheFetch_changesNothing(firstWrite: FirstWrite) async throws {
        let chat = try KeyChangeScenario(holdsFirstSend: true)
        await chat.open()
        try chat.bobReinstalls()
        chat.server.holdsFetches = true
        chat.server.withholdsReceipts = true
        let send = try chat.send("m1")
        await chat.transport.writes.wait(for: 1)
        chat.transport.answer("m1", .recipientKeysChanged)
        await chat.server.fetches.wait(for: 1)

        chat.transport.failsSends = firstWrite == .fails
        chat.transport.release()
        await settle()
        await settle()
        #expect(chat.clock.sleeps.isEmpty)
        #expect(chat.reports.isEmpty)

        chat.transport.failsSends = false
        chat.server.withholdsReceipts = false
        chat.server.releaseFetch()
        await send.value
        #expect(chat.reports == ["m1 sent"])
        #expect(try chat.server.openStored() == ["m1"])
    }

    enum RoundStep: CaseIterable { case fetching, waitingForAnswers, writingAgain, waitingForItsReceipt }

    @Test(arguments: RoundStep.allCases)
    func connectionLostDuringARound_failsEveryMessageAtOnce(step: RoundStep) async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        chat.server.holdsFetches = true
        var sends = try await chat.sendWithoutReceipts("m1", "m2")
        await chat.giveReceipts(step == .fetching || step == .waitingForAnswers ? 1 : 2)
        await chat.server.fetches.wait(for: 1)
        sends.append(try chat.send("m3"))
        await settle()
        chat.server.withholdsReceipts = true
        chat.transport.holdsNextSend = step == .writingAgain
        if step == .waitingForItsReceipt {
            // The first message is written again and the second is held as it is, so the round, and the third, wait.
            chat.transport.answerTo = { [server = chat.server, unowned transport = chat.transport] in
                transport.holdsNextSend = true
                return server.receive($0)
            }
        }
        if step != .fetching { chat.server.releaseFetch() }
        switch step {
        case .fetching: break
        case .waitingForAnswers: await chat.sessions.replacements.wait(for: 1)
        case .writingAgain: await chat.transport.writes.wait(for: 3)
        case .waitingForItsReceipt:
            await chat.clock.sleeps.wait(for: 3)
            await chat.transport.writes.wait(for: 4)
        }
        await settle()
        let written = chat.transport.writes.count
        #expect(written == [.fetching: 2, .waitingForAnswers: 2, .writingAgain: 3, .waitingForItsReceipt: 4][step])
        let before = try chat.alice.trustState(of: "bob")

        chat.transport.drop()
        for send in sends { await send.value }
        #expect(chat.reports == ["m1 failed", "m2 failed", "m3 failed"])
        #expect(try chat.storedStatuses() == [.failed, .failed, .failed])

        // Keys that come after all must not replace a session the chat's next connection may have.
        chat.server.releaseFetch()
        // Neither must the end of a held write change anything.
        chat.transport.release()
        await settle()
        await settle()
        #expect(chat.sessions.replacements.count == (step == .fetching ? 0 : 1))
        #expect(try chat.alice.trustState(of: "bob") == before)
        #expect(chat.transport.writes.count == written)
        #expect(chat.reports == ["m1 failed", "m2 failed", "m3 failed"])
        #expect(chat.clock.sleeping < 1)
    }

    /// The messages held back during the first round are refused themselves once they go out.
    @Test func keysChangeAgainBeforeTheRelease_heldMessagesAreRecoveredTogether() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        let newestBob = try Install("bob")
        chat.transport.answerTo = { [server = chat.server] envelope in
            let outcome = server.receive(envelope)
            if envelope.messageId == "m1", outcome == .accepted { server.contact = newestBob }
            return outcome
        }
        chat.server.holdsFetches = true
        var sends = [try chat.send("m1")]
        await chat.server.fetches.wait(for: 1)
        sends += [try chat.send("m2"), try chat.send("m3")]
        await settle()
        #expect(chat.writtenIds == ["m1"])

        chat.server.holdsFetches = false
        chat.server.releaseFetch()
        for send in sends { await send.value }

        #expect(chat.reports == ["m1 sent", "m2 sent", "m3 sent"])
        #expect(try chat.server.openStored() == ["m1", "m2", "m3"])
        #expect(chat.server.fetches.count == 2)
        #expect(chat.transport.sent.last?.toIdentityKey == newestBob.identityKey.base64EncodedString())
    }

    enum Refusal: CaseIterable { case keysChanged, keysChangedTwice, rejected }

    /// Changed keys are expected and recovered from. A message that stays refused is an error.
    @Test(arguments: Refusal.allCases)
    func refusal_isLoggedAsAnError_unlessItIsRecoveredFrom(refusal: Refusal) async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        chat.server.refusesEverything = refusal == .keysChangedTwice
        if refusal == .rejected { chat.transport.answerTo = { _ in .rejected } }
        let messageId = UUID().uuidString.lowercased()
        let start = Date()

        await (try chat.send(messageId)).value

        func lines(_ level: OSLogEntryLog.Level) throws -> [String] {
            try logged(category: "conversation", level: level, since: start)
                .filter { $0.contains(messageId) && $0.contains("efused") }
        }
        let refused = "Message refused messageId=\(messageId) outcome="
        let notice = refused + "recipientKeysChanged"
        let expected: (notices: [String], errors: [String]) = switch refusal {
        case .keysChanged: ([notice], [])
        case .keysChangedTwice: ([notice, notice], ["Refused again messageId=\(messageId)"])
        case .rejected: ([], [refused + "rejected"])
        }
        #expect(try lines(.notice) == expected.notices)
        #expect(try lines(.error) == expected.errors)
        #expect(chat.reports == ["\(messageId) \(refusal == .keysChanged ? "sent" : "failed")"])
    }

    /// A known limit (design.md, error handling): the late message brings the old session back for a moment.
    @Test func lateOldKeyMessageBeforeTheResend_failsTheMessage_andTheNextRecovers() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        let oldBob = chat.server.contact
        let late = try oldBob.encrypt("late", to: "alice")
        try chat.bobReinstalls()
        // The second message's missing answer keeps the first waiting with its new session.
        let sends = try await chat.sendWithoutReceipts("m1", "m2")
        await chat.giveReceipts(1)
        await chat.sessions.replacements.wait(for: 1)
        #expect(try chat.alice.decrypt(late, from: "bob") == "late")
        #expect(try chat.alice.storedKey(of: "bob") == oldBob.identityKey)

        chat.clock.advance(by: .seconds(10))
        for send in sends { await send.value }
        #expect(chat.reports == ["m2 failed", "m1 failed"])
        #expect(try chat.storedStatuses() == [.failed, .failed])
        #expect(chat.writtenIds == ["m1", "m2", "m1"])
        #expect(chat.server.fetches.count == 1)

        await (try chat.send("m3")).value
        #expect(chat.reports.last == "m3 sent")
        #expect(chat.server.fetches.count == 2)
        #expect(try chat.server.openStored() == ["m3"])
    }
}
