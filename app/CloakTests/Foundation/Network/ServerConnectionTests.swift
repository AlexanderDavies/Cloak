import Foundation
import Testing
@testable import Cloak

private typealias Scenario = ServerConnectionScenario

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ServerConnectionTests {
    // MARK: - Coming back

    @Test("spec:messaging/lost-connection-comes-back")
    func lostConnection_connectsAgain() async {
        let test = Scenario()
        await test.open()
        #expect(test.connection.state == .open)

        test.transport(0).drop()
        await test.lost.wait(for: 1)
        #expect(test.connection.state == .closed)
        await test.clock.sleeps.wait(for: 4)
        #expect(await test.expectAttempt(after: .seconds(1)))
        await test.opened.wait(for: 2)

        #expect(test.connection.state == .open)
        #expect(test.losses == [.lost])
        #expect(test.transport(0).disconnects.count == 1)
    }

    @Test("spec:messaging/network-return-reconnects-at-once")
    func networkReturns_whileWaiting_connectsAtOnce() async {
        let test = Scenario()
        await test.open()
        test.transport(0).drop()
        await test.clock.sleeps.wait(for: 4)

        test.network.comeBack()
        await test.opened.wait(for: 2)
        await test.clock.sleeps.wait(for: 5)

        // The wait was cut short, so only the next ping is due.
        #expect(test.clock.sleeping == 1)
        #expect(test.connection.nextAttempt == nil)
    }

    /// The attempt may have begun without a network.
    @Test func networkReturns_whileConnecting_aFailureIsTriedAgainOnceAtOnce() async {
        let test = Scenario([ScriptedTransport(failures: 1, holdsFirst: true), ScriptedTransport(failures: 1)])
        test.connection.start()
        await test.made.wait(for: 1)
        await test.transport(0).attempts.wait(for: 1)

        test.network.comeBack()
        await test.network.reads.wait(for: 2)
        #expect(test.made.count == 1)
        test.transport(0).release()
        await test.made.wait(for: 2)
        await test.clock.sleeps.wait(for: 2)

        // The second failure is an ordinary one, and the first of the backoff.
        #expect(test.made.count == 2)
        #expect(await test.expectAttempt(after: .seconds(1)))
        await test.opened.wait(for: 1)
    }

    @Test func connectingOrOpen_networkReturnAndConnectNow_makeNoNewAttempt() async {
        let test = Scenario([ScriptedTransport(holdsFirst: true)])
        test.connection.start()
        await test.made.wait(for: 1)
        await test.transport(0).attempts.wait(for: 1)

        test.connection.connectNow()
        test.network.comeBack()
        await test.network.reads.wait(for: 2)
        #expect(test.made.count == 1)
        #expect(test.connection.state == .connecting)

        test.transport(0).release()
        await test.opened.wait(for: 1)
        test.connection.connectNow()
        test.network.comeBack()
        await test.network.reads.wait(for: 3)
        #expect(test.made.count == 1)
        #expect(test.connection.state == .open)
    }

    /// A failed attempt was never open, so nothing is reported lost.
    @Test func backoff_growsBetweenFailedAttempts() async {
        let test = Scenario((1...7).map { _ in ScriptedTransport(failures: 1) })
        test.connection.start()

        for (number, seconds) in [1, 2, 4, 8, 16, 30, 30].enumerated() {
            await test.clock.sleeps.wait(for: number + 2)
            #expect(test.connection.state == .closed)
            #expect(await test.expectAttempt(after: .seconds(seconds)))
        }
        await test.opened.wait(for: 1)

        #expect(test.losses.isEmpty)
        #expect(test.made.count == 8)
    }

    @Test func openedAndClosedAtOnce_keepsTheBackoff() async {
        let test = Scenario()
        await test.open()
        test.transport(0).drop()
        await test.clock.sleeps.wait(for: 4)
        #expect(await test.expectAttempt(after: .seconds(1)))
        await test.clock.sleeps.wait(for: 5)

        // Just short of 30 seconds is not long enough either.
        test.clock.advance(by: .milliseconds(29_999))
        test.transport(1).drop()
        await test.clock.sleeps.wait(for: 7)
        #expect(await test.expectAttempt(after: .seconds(2)))
        await test.clock.sleeps.wait(for: 8)

        // Open for 30 seconds: its ping has a limit, and the next ping is due.
        test.clock.advance(by: .seconds(30))
        await test.clock.sleeps.wait(for: 10)
        test.transport(2).drop()
        await test.clock.sleeps.wait(for: 12)
        #expect(await test.expectAttempt(after: .seconds(1)))
    }

    @Test func serverClose_isReportedAsSuch() async {
        let test = Scenario()
        await test.open()

        test.transport(0).closeByServer()
        await test.lost.wait(for: 1)
        #expect(test.losses == [.closedByServer])

        // Any other end is a lost connection, also one without an error.
        test.connection.connectNow()
        await test.opened.wait(for: 2)
        test.transport(1).endReading(throwing: nil)
        await test.lost.wait(for: 2)
        #expect(test.losses == [.closedByServer, .lost])
    }

    /// A server that cannot store closes each connection soon after it opens. Each is lost, and none lasts long enough
    /// for the backoff to start again.
    @Test func serverCannotStore_eachTime_waitsLongerBeforeConnecting() async {
        let test = Scenario()
        await test.open()

        for (number, seconds) in [1, 2, 4, 8, 16, 30, 30].enumerated() {
            test.transport(number).close(code: 4503)
            await test.lost.wait(for: number + 1)
            // The next attempt, and the 3 seconds after which the app counts as away.
            await test.clock.sleeps.wait(for: 3 * number + 4)
            var left = Duration.seconds(seconds)
            if left > .seconds(3) {
                test.clock.advance(by: .seconds(3))
                await settle()
                left -= .seconds(3)
            }
            #expect(await test.expectAttempt(after: left))
            await test.opened.wait(for: number + 2)
            await test.clock.sleeps.wait(for: 3 * number + 5)
        }

        #expect(test.losses == Array(repeating: .lost, count: 7))
    }

    // MARK: - Signing in

    @Test("spec:sign-in-session/refused-chat-connection-is-retried-once")
    func refused401_renewsOnce() async {
        let tokens = FakeAccessTokens()
        let test = Scenario([ScriptedTransport(refusing: ["access-old"])], tokens: tokens)
        await test.open()

        #expect(test.transport(0).acceptedTokens == ["access-new"])
        #expect(await tokens.refused == ["access-old"])
        #expect(test.made.count == 1)
    }

    @Test func refusedAgainAfterRenewing_waitsLikeAnyFailure() async {
        let test = Scenario([ScriptedTransport(refusing: ["access-old", "access-new"])])
        test.connection.start()
        await test.clock.sleeps.wait(for: 2)

        #expect(test.transport(0).attempts.count == 2)
        #expect(await test.expectAttempt(after: .seconds(1)))
        await test.opened.wait(for: 1)
    }

    /// The attempt may have used the ended sign-in.
    @Test func signedInAgain_whileConnecting_aFailureIsTriedAgainOnceAtOnce() async {
        let test = Scenario([ScriptedTransport(failures: 1, holdsFirst: true), ScriptedTransport(failures: 1)])
        test.connection.start()
        await test.made.wait(for: 1)
        await test.transport(0).attempts.wait(for: 1)

        test.connection.signedInAgain()
        #expect(test.made.count == 1)
        test.transport(0).release()
        await test.made.wait(for: 2)
        await test.clock.sleeps.wait(for: 2)

        // The second failure is an ordinary one, and the first of the backoff.
        #expect(test.made.count == 2)
        #expect(await test.expectAttempt(after: .seconds(1)))
        await test.opened.wait(for: 1)
    }

    @Test func signedInAgain_whileWaiting_connectsAtOnce() async {
        let test = Scenario([ScriptedTransport(failures: 1)])
        test.connection.start()
        await test.clock.sleeps.wait(for: 2)

        test.connection.signedInAgain()
        await test.opened.wait(for: 1)

        #expect(test.made.count == 2)
    }

    // MARK: - Starting

    @Test func startedTwice_connectsOnce() async {
        let test = Scenario()
        test.connection.start()
        test.connection.start()
        await test.opened.wait(for: 1)
        test.connection.start()

        #expect(test.made.count == 1)
        #expect(test.connection.state == .open)
    }

    @Test func notStarted_connectsForNothing() {
        let test = Scenario()

        test.connection.connectNow()
        test.connection.signedInAgain()

        #expect(test.connection.run == nil)
        #expect(test.made.isEmpty)
        #expect(!test.connection.hasBeenAwayLong)
    }

    // MARK: - Away for long

    @Test func awayFor3Seconds_isLong() async {
        let test = Scenario([ScriptedTransport(holdsFirst: true)])
        test.connection.start()
        await test.clock.sleeps.wait(for: 1)

        test.clock.advance(by: .milliseconds(2_999))
        #expect(test.clock.sleeping == 1)
        #expect(!test.connection.hasBeenAwayLong)
        test.clock.advance(by: .milliseconds(1))
        await waitUntil { test.connection.hasBeenAwayLong }
        #expect(test.connection.hasBeenAwayLong)

        test.connection.stop()
        #expect(!test.connection.hasBeenAwayLong)
        test.transport(0).release()
    }

    @Test func openAgain_isNotLong() async {
        let test = Scenario([ScriptedTransport(), ScriptedTransport(failures: 1)])
        await test.open()
        test.transport(0).drop()
        await test.clock.sleeps.wait(for: 4)
        #expect(!test.connection.hasBeenAwayLong)
        #expect(await test.expectAttempt(after: .seconds(1)))
        await test.clock.sleeps.wait(for: 5)

        // Counted from the loss, not from the failed attempt.
        #expect(await test.expectAttempt(after: .seconds(2)))
        await test.opened.wait(for: 2)
        await test.clock.sleeps.wait(for: 6)
        #expect(!test.connection.hasBeenAwayLong)

        // Opening also ends a count that has not reached 3 seconds.
        #expect(test.clock.sleeping == 1)
    }

    @Test func longAway_endsOnOpening() async {
        let test = Scenario([ScriptedTransport(holdsFirst: true)])
        test.connection.start()
        await test.clock.sleeps.wait(for: 1)
        test.clock.advance(by: .seconds(3))
        await waitUntil { test.connection.hasBeenAwayLong }
        await test.transport(0).attempts.wait(for: 1)

        test.transport(0).release()
        await test.opened.wait(for: 1)

        #expect(!test.connection.hasBeenAwayLong)
    }

    // MARK: - Sending

    @Test func send_unlessOpen_throwsNotConnected() async throws {
        let test = Scenario([ScriptedTransport(holdsFirst: true)])
        let message = Scenario.message("m1")
        await #expect(throws: WebSocketTransportError.notConnected) { try await test.connection.send(message) }
        test.connection.start()
        await test.made.wait(for: 1)
        await test.transport(0).attempts.wait(for: 1)
        await #expect(throws: WebSocketTransportError.notConnected) { try await test.connection.send(message) }

        test.transport(0).release()
        await test.opened.wait(for: 1)
        try await test.connection.send(message)
        #expect(test.transport(0).sent == [message])

        test.connection.stop()
        await #expect(throws: WebSocketTransportError.notConnected) { try await test.connection.send(message) }
        #expect(test.transport(0).writes.count == 1)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        while !condition(), !Task.isCancelled { await Task.yield() }
    }
}

// MARK: - The network returns while open

extension ServerConnectionTests {
    /// It may have been made over the network that is gone.
    @Test func networkReturns_whileOpen_checksTheConnectionAtOnce() async {
        let test = Scenario()
        await test.open()
        test.transport(0).holdsPings = true

        test.network.comeBack()
        await test.transport(0).pings.wait(for: 1)
        await test.clock.sleeps.wait(for: 3)
        #expect(test.clock.now.offset == .zero)
        // Whoever checks meanwhile, and another return, share that ping.
        let check = Task { await test.connection.check() }
        test.network.comeBack()
        await settle()
        #expect(test.transport(0).pings.count == 1)

        test.transport(0).holdsPings = false
        test.transport(0).answerPings()

        #expect(await check.value)
        #expect(test.connection.state == .open)
        #expect(test.made.count == 1)
        #expect(test.losses.isEmpty)
    }

    @Test func networkReturns_whileOpenButDead_connectsAgainAfterThePongLimit() async {
        let test = Scenario()
        await test.open()
        test.transport(0).holdsPings = true

        test.network.comeBack()
        await test.transport(0).pings.wait(for: 1)
        await test.clock.sleeps.wait(for: 3)
        test.clock.advance(by: .seconds(5))
        await test.lost.wait(for: 1)
        await test.clock.sleeps.wait(for: 5)
        #expect(await test.expectAttempt(after: .seconds(1)))
        await test.opened.wait(for: 2)

        #expect(test.losses == [.lost])
        test.transport(0).answerPings()
    }

    /// The network says nothing about an open connection when the user signs in again.
    @Test func signedInAgain_whileOpen_checksNothing() async {
        let test = Scenario()
        await test.open()

        test.connection.signedInAgain()
        await settle()

        #expect(test.transport(0).pings.isEmpty)
        #expect(test.made.count == 1)
    }
}
