import Foundation
import Testing
@testable import Cloak

private typealias Scenario = ServerConnectionScenario

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ServerConnectionCheckTests {
    /// Open, with a check whose ping has no answer yet. Three sleeps have begun: two are asleep.
    private func checking(_ test: Scenario) async -> Task<Bool, Never> {
        await test.open()
        test.transport(0).holdsPings = true
        let check = Task { await test.connection.check() }
        await test.transport(0).pings.wait(for: 1)
        await test.clock.sleeps.wait(for: 3)
        return check
    }

    @Test("spec:messaging/silent-connection-is-replaced")
    func unansweredPing_replacesTheConnection() async {
        let test = Scenario()
        await test.open()
        test.transport(0).holdsPings = true

        test.clock.advance(by: .seconds(30))
        await test.transport(0).pings.wait(for: 1)
        await test.clock.sleeps.wait(for: 3)
        test.clock.advance(by: .milliseconds(4_999))
        #expect(test.clock.sleeping == 1)
        #expect(test.connection.state == .open)
        test.clock.advance(by: .milliseconds(1))
        await test.lost.wait(for: 1)
        // The loss's two, and one of the pings, which ends as it begins.
        await test.clock.sleeps.wait(for: 6)
        #expect(await test.expectAttempt(after: .seconds(1)))
        await test.opened.wait(for: 2)

        #expect(test.losses == [.lost])
        test.transport(0).answerPings()
    }

    @Test func pingEvery30Seconds() async {
        let test = Scenario()
        await test.open()

        for number in 1...3 {
            test.clock.advance(by: .milliseconds(29_999))
            #expect(test.clock.sleeping == 1)
            #expect(test.transport(0).pings.count == number - 1)
            test.clock.advance(by: .milliseconds(1))
            await test.transport(0).pings.wait(for: number)
            // The ping's limit, then the wait for the next one.
            await test.clock.sleeps.wait(for: 2 + number * 2)
        }

        #expect(test.connection.state == .open)
        #expect(test.losses.isEmpty)
    }

    @Test func check_answered_isTrue() async {
        let test = Scenario()
        let check = await checking(test)

        test.transport(0).answerPings()

        #expect(await check.value)
        #expect(test.connection.state == .open)
        // Its limit is over: only the next ping is due.
        #expect(test.clock.sleeping == 1)
    }

    @Test func check_unanswered_losesTheConnection() async {
        let test = Scenario()
        let check = await checking(test)

        test.clock.advance(by: .seconds(5))

        #expect(await check.value == false)
        #expect(test.losses == [.lost])
        #expect(test.connection.state == .closed)
        test.transport(0).answerPings()
    }

    @Test func check_unlessOpen_isFalse() async {
        let test = Scenario()

        #expect(await test.connection.check() == false)

        await test.open()
        test.connection.stop()
        #expect(await test.connection.check() == false)
        #expect(test.transport(0).pings.isEmpty)
    }

    @Test func checkedTwiceAtOnce_pingsOnce() async {
        let test = Scenario()
        let first = await checking(test)
        var secondBegan = false
        let second = Task {
            secondBegan = true
            return await test.connection.check()
        }
        while !secondBegan { await Task.yield() }

        test.transport(0).answerPings()

        #expect(await first.value)
        #expect(await second.value)
        #expect(test.transport(0).pings.count == 1)
    }

    /// The new connection has a check of its own out, which only its own pong may answer.
    @Test func pongAfterTheLimit_changesNothing() async {
        let test = Scenario()
        let old = await checking(test)
        test.clock.advance(by: .seconds(5))
        #expect(await old.value == false)
        test.connection.connectNow()
        await test.opened.wait(for: 2)
        test.transport(1).holdsPings = true
        var answer: Bool?
        let new = Task { answer = await test.connection.check() }
        await test.transport(1).pings.wait(for: 1)

        test.transport(0).answerPings()
        await test.transport(0).pingsAnswered.wait(for: 1)
        await settle()

        #expect(answer == nil)
        #expect(test.connection.state == .open)
        #expect(test.losses == [.lost])
        test.transport(1).answerPings()
        await new.value
        #expect(answer == true)
    }

    /// Only the end of the stream says why the connection ended.
    @Test(arguments: [false, true])
    func serverClosesDuringACheck_isNotReportedAsLost(pingFails: Bool) async {
        let test = Scenario()
        await test.open()
        test.transport(0).holdsPings = true
        test.transport(0).failsPings = pingFails
        let check = Task { await test.connection.check() }
        await test.transport(0).pings.wait(for: 1)
        await test.clock.sleeps.wait(for: 3)
        if pingFails {
            test.transport(0).answerPings()
            await test.transport(0).pingsAnswered.wait(for: 1)
            await settle()
        }

        test.transport(0).closeByServer()

        #expect(await check.value == false)
        #expect(test.losses == [.closedByServer])
        test.transport(0).answerPings()
    }

    @Test func pingThatFails_isNoAnswer() async {
        let test = Scenario()
        await test.open()
        test.transport(0).failsPings = true
        let check = Task { await test.connection.check() }
        await test.clock.sleeps.wait(for: 3)

        test.clock.advance(by: .seconds(5))

        #expect(await check.value == false)
        #expect(test.losses == [.lost])
    }

    /// The pong has come, but whoever checks has not been told: the check first cancels its limit, the only sleep it
    /// cancels.
    @Test func stoppedAsThePongComes_isFalse() async {
        let test = Scenario()
        let check = await checking(test)
        test.clock.onNextCancel { test.connection.stop() }

        test.transport(0).answerPings()

        #expect(await check.value == false)
        #expect(test.connection.state == .closed)
        #expect(test.losses.isEmpty)
    }

    @Test(arguments: [false, true])
    func stoppedDuringACheck_isFalse_andReportsNothing(forGood: Bool) async {
        let test = Scenario()
        let check = await checking(test)

        if forGood { test.connection.end() } else { test.connection.stop() }

        #expect(await check.value == false)
        #expect(test.losses.isEmpty)
        #expect(test.clock.sleeping == 0)
        test.transport(0).answerPings()
    }
}
