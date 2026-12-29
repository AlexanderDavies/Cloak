import Testing
@testable import Cloak

private typealias Scenario = ServerConnectionScenario

/// The network returns while the connection is open. The suite itself is in `ServerConnectionTests.swift`; these are
/// apart to keep it within the length limit.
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

    /// Once for each return: a server that answers no check is not hammered.
    @Test func networkReturns_whileOpenButDead_connectsAtOnceAfterThePongLimit() async {
        let test = Scenario([ScriptedTransport(), ScriptedTransport(failures: 1)])
        await test.open()
        test.transport(0).holdsPings = true

        test.network.comeBack()
        await test.transport(0).pings.wait(for: 1)
        await test.clock.sleeps.wait(for: 3)
        test.clock.advance(by: .seconds(5))
        await test.lost.wait(for: 1)
        #expect(test.made.count == 2)

        // The failure of that attempt is an ordinary one, and the first of the backoff.
        await test.clock.sleeps.wait(for: 5)
        #expect(await test.expectAttempt(after: .seconds(1)))
        await test.opened.wait(for: 2)

        #expect(test.losses == [.lost])
        test.transport(0).answerPings()
    }

    /// Reading noticed the end before the ping's time was over.
    @Test func networkReturns_theConnectionEndsDuringTheCheck_connectsAtOnce() async {
        let test = Scenario()
        await test.open()
        test.transport(0).holdsPings = true
        test.network.comeBack()
        await test.transport(0).pings.wait(for: 1)

        test.transport(0).drop()
        await test.lost.wait(for: 1)

        #expect(test.made.count == 2)
        #expect(test.clock.now.offset == .zero)
        test.transport(0).answerPings()
    }

    /// The network returned before the connection opened, or the check was answered: a later end is an ordinary one.
    @Test(arguments: [true, false])
    func networkReturnedEarlier_aLaterLossWaits(whileConnecting: Bool) async {
        let test = Scenario([ScriptedTransport(holdsFirst: whileConnecting)])
        if whileConnecting {
            test.connection.start()
            await test.made.wait(for: 1)
            await test.transport(0).attempts.wait(for: 1)
            test.network.comeBack()
            await test.network.reads.wait(for: 2)
            test.transport(0).release()
            await test.opened.wait(for: 1)
        } else {
            await test.open()
            test.network.comeBack()
            await test.network.reads.wait(for: 2)
            #expect(test.transport(0).pings.count == 1)
        }

        test.transport(0).drop()
        await test.lost.wait(for: 1)

        #expect(test.made.count == 1)
        #expect(test.connection.nextAttempt != nil)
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
