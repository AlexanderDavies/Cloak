import Foundation
import Testing
@testable import Cloak

/// How a round of recovery overlaps with receipts, writes, deadlines and the end of the connection. The suite itself is
/// in `KeyChangeResendTests.swift`; these are apart to keep it within the length limit.
extension KeyChangeResendTests {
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

    enum RoundStep: CaseIterable { case fetching, waitingForAnswers }

    @Test(arguments: RoundStep.allCases)
    func connectionLostDuringARound_failsEveryMessageAtOnce(step: RoundStep) async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        chat.server.holdsFetches = step == .fetching
        var sends = try await chat.sendWithoutReceipts("m1", "m2")
        await chat.giveReceipts(1)
        await (step == .fetching ? chat.server.fetches : chat.sessions.replacements).wait(for: 1)
        sends.append(try chat.send("m3"))
        await settle()
        let before = try chat.alice.trustState(of: "bob")

        chat.transport.drop()
        for send in sends { await send.value }
        #expect(chat.reports == ["m1 failed", "m2 failed", "m3 failed"])
        #expect(try chat.storedStatuses() == [.failed, .failed, .failed])

        // Keys that come after all must not replace a session the chat's next connection may have.
        chat.server.releaseFetch()
        await settle()
        await settle()
        #expect(chat.sessions.replacements.count == (step == .fetching ? 0 : 1))
        #expect(try chat.alice.trustState(of: "bob") == before)
        #expect(chat.writtenIds == ["m1", "m2"])
    }
}
