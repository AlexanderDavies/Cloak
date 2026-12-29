import Foundation
import Testing
@testable import Cloak

private typealias Scenario = ServerConnectionScenario

/// What was under way when the connection was stopped or ended must not act afterwards.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ServerConnectionStopTests {
    enum Way: CaseIterable { case stop, end }

    private func close(_ test: Scenario, _ way: Way) {
        switch way {
        case .stop: test.connection.stop()
        case .end: test.connection.end()
        }
    }

    /// Nothing but `start()` connects a stopped connection, and nothing an ended one.
    private func expectClosed(_ test: Scenario, _ way: Way) async {
        #expect(test.connection.state == .closed)
        #expect(test.losses.isEmpty)
        #expect(test.clock.sleeping == 0)
        let (attempts, opens) = (test.made.count, test.opened.count)
        test.connection.connectNow()
        test.connection.signedInAgain()
        #expect(test.made.count == attempts)
        test.connection.start()
        switch way {
        case .stop:
            #expect(test.made.count == attempts + 1)
            await test.opened.wait(for: opens + 1)
            #expect(test.connection.state == .open)
        case .end:
            #expect(test.made.count == attempts)
            #expect(test.connection.state == .closed)
        }
    }

    // MARK: - While open, waiting or connecting

    @Test func stop_connectsNoMore_untilStarted() async { await closedWhileOpen(.stop) }

    @Test func end_isFinal() async { await closedWhileOpen(.end) }

    private func closedWhileOpen(_ way: Way) async {
        let test = Scenario()
        await test.open()
        let run = test.connection.run

        close(test, way)
        await run?.value
        await test.transport(0).disconnects.wait(for: 1)
        await test.network.listeningEnded.wait(for: 1)

        await expectClosed(test, way)
    }

    @Test(arguments: Way.allCases)
    func closedWhileWaiting_theAttemptIsNotMade(way: Way) async {
        let test = Scenario([ScriptedTransport(failures: 1)])
        test.connection.start()
        await test.clock.sleeps.wait(for: 2)
        let wait = test.connection.nextAttempt
        #expect(wait != nil)

        close(test, way)
        await wait?.value

        #expect(test.made.count == 1)
        await expectClosed(test, way)
    }

    /// The wait is over, but its task has not had its turn.
    @Test(arguments: Way.allCases)
    func closedAsTheWaitEnds_theAttemptIsNotMade(way: Way) async {
        let test = Scenario([ScriptedTransport(failures: 1)])
        test.connection.start()
        await test.clock.sleeps.wait(for: 2)
        let wait = test.connection.nextAttempt

        test.clock.advance(by: .seconds(1))
        close(test, way)
        await wait?.value

        #expect(test.made.count == 1)
        await expectClosed(test, way)
    }

    @Test(arguments: Way.allCases)
    func closedBeforeTheAttemptBegan_nothingIsSent(way: Way) async {
        let test = Scenario()
        test.connection.start()
        let run = test.connection.run

        close(test, way)
        await run?.value

        #expect(test.transport(0).attempts.isEmpty)
    }

    /// The server's answer comes too late, whether it accepts or not.
    @Test(arguments: Way.allCases, [0, 1])
    func closedWhileConnecting_aLateAnswerIsIgnored(way: Way, failures: Int) async {
        let test = Scenario([ScriptedTransport(failures: failures, holdsFirst: true)])
        test.connection.start()
        await test.made.wait(for: 1)
        await test.transport(0).attempts.wait(for: 1)
        await test.clock.sleeps.wait(for: 1)
        let run = test.connection.run
        // Also when it was to be made again if it failed.
        test.connection.signedInAgain()

        close(test, way)
        await test.transport(0).disconnects.wait(for: 1)
        test.transport(0).release()
        await run?.value

        #expect(test.opened.isEmpty)
        #expect(test.connection.nextAttempt == nil)
        #expect(test.made.count == 1)
        // One accepted after all is closed after all.
        #expect(test.transport(0).disconnects.count == (failures == 0 ? 2 : 1))
        await expectClosed(test, way)
    }

    /// Accepted, but not yet reported open.
    @Test(arguments: Way.allCases)
    func closedWhileAskingForTheFrames_itNeverOpens(way: Way) async {
        let transport = ScriptedTransport()
        let test = Scenario([transport])
        transport.onSubscribe = { close(test, way) }
        test.connection.start()
        await test.clock.sleeps.wait(for: 1)

        await test.connection.run?.value

        #expect(test.opened.isEmpty)
        await expectClosed(test, way)
    }

    @Test(arguments: Way.allCases)
    func closedDuringATokenRenewal_theNewTokenIsNotUsed(way: Way) async {
        let tokens = HeldRenewal()
        let test = Scenario([ScriptedTransport(refusing: ["old"])], tokens: tokens)
        test.connection.start()
        await tokens.renewals.wait(for: 1)
        let run = test.connection.run

        close(test, way)
        tokens.release()
        await run?.value

        #expect(test.transport(0).attempts.count == 1)
        #expect(test.opened.isEmpty)
        #expect(test.made.count == 1)
    }

    /// The old attempt's answer comes while a new one is connecting.
    @Test(arguments: [0, 1])
    func startedAgain_theOldAttemptsAnswerIsIgnored(failures: Int) async {
        let test = Scenario([
            ScriptedTransport(failures: failures, holdsFirst: true), ScriptedTransport(holdsFirst: true)
        ])
        test.connection.start()
        await test.made.wait(for: 1)
        await test.transport(0).attempts.wait(for: 1)
        let old = test.connection.run
        test.connection.stop()
        test.connection.start()
        await test.transport(1).attempts.wait(for: 1)

        test.transport(0).release()
        await old?.value

        #expect(test.connection.state == .connecting)
        #expect(test.opened.isEmpty)
        #expect(test.connection.nextAttempt == nil)
        test.transport(1).release()
        await test.opened.wait(for: 1)
        #expect(test.made.count == 2)
    }

    @Test func stoppedByWhoeverHearsOfTheLoss_connectsNoMore() async {
        let test = Scenario()
        await test.open()
        test.connection.onLoss = { _ in
            test.connection.stop()
            test.lost.record()
        }

        test.transport(0).drop()
        await test.lost.wait(for: 1)
        // The loss's two waits were cancelled before they began, and end as soon as they do.
        await test.clock.sleeps.wait(for: 4)

        #expect(test.connection.nextAttempt == nil)
        await expectClosed(test, .stop)
    }

    // MARK: - Frames

    @Test func frames_areHandledOneAfterAnother() async {
        let test = Scenario()
        await test.open()
        test.holdsHandling = true

        test.transport(0).deliver(Scenario.message("m1"))
        test.transport(0).deliver(Scenario.message("m2"))
        await test.handling.wait(for: 1)
        await settle()
        #expect(test.handled == ["m1"])

        test.finishHandling()
        await test.handling.wait(for: 2)
        #expect(test.handled == ["m1", "m2"])
        test.finishHandling()
    }

    @Test(arguments: Way.allCases)
    func closedWhileHandlingAFrame_theNextOneIsLeft(way: Way) async {
        let test = Scenario()
        await test.open()
        test.holdsHandling = true
        test.transport(0).deliver(Scenario.message("m1"))
        test.transport(0).deliver(Scenario.message("m2"))
        await test.handling.wait(for: 1)
        let run = test.connection.run

        close(test, way)
        test.finishHandling()
        await run?.value

        #expect(test.handled == ["m1"])
        // Closing must not cancel a save half-way.
        #expect(test.cancellations == [false])
        await expectClosed(test, way)
    }

    /// The frame has been read, but its handling has not begun: the earlier connection's last frame is in its way.
    @Test(arguments: Way.allCases)
    func closedWhileAFrameWaitsForAnEarlierConnections_itIsLeft(way: Way) async {
        let test = await frameWaitingForAnEarlierConnections()
        let run = test.connection.run

        close(test, way)
        test.finishHandling()
        await run?.value

        #expect(test.handled == ["old"])
    }

    /// Also across connections, and what the old one had not handed over yet is not handled.
    @Test func newConnectionsFrame_waitsForTheOldOnesLastFrame() async {
        let test = await frameWaitingForAnEarlierConnections()
        #expect(test.handled == ["old"])

        test.finishHandling()
        await test.handling.wait(for: 2)
        test.finishHandling()

        #expect(test.handled == ["old", "new"])
    }

    /// A second connection has read "new", while the first one's "old" is still being handled and its "left" is unread.
    private func frameWaitingForAnEarlierConnections() async -> Scenario {
        let test = Scenario()
        await test.open()
        test.holdsHandling = true
        test.transport(0).deliver(Scenario.message("old"))
        test.transport(0).deliver(Scenario.message("left"))
        await test.handling.wait(for: 1)
        test.connection.stop()
        test.connection.start()
        await test.opened.wait(for: 2)
        test.transport(1).deliver(Scenario.message("new"))
        await test.transport(1).framesGiven.wait(for: 1)
        await settle()
        return test
    }
}
