import Foundation
import Testing
@testable import Cloak

private typealias Scenario = MessagingScenario

/// Coming to the front, leaving, signing in again and signing out.
@Suite(.timeLimit(.minutes(1))) @MainActor struct MessagingLifecycleTests {
    /// "m1" has been written and has no answer yet, with "m2" behind it.
    private func trying() async throws -> (test: Scenario, first: String) {
        let test = try Scenario([ScriptedTransport(receipt: nil)])
        await test.open()
        let first = try test.add("m1")
        try test.add("m2")
        await test.transport(0).writes.wait(for: 1)
        return (test, first)
    }

    // MARK: - The background

    @Test("spec:messaging/connection-closes-in-the-background")
    func background_finishesTheTry_thenCloses() async throws {
        let (test, first) = try await trying()
        let leaving = Task { await test.messaging.enterBackground() }
        await settle()
        #expect(test.connection.state == .open)

        test.transport(0).answer(first, .accepted)
        await leaving.value

        #expect(test.connection.state == .closed)
        #expect(try test.statuses() == ["m1": .sent, "m2": .sending])
        #expect(test.transport(0).sent.count == 1)
        await test.passAMinute()
        #expect(test.made.count == 1)

        await test.open()
        await test.wait { (try? test.statuses()["m2"]) == .sent }
        #expect(test.transport(1).sent.count == 1)
    }

    @Test func backInFrontWhileFinishing_keepsTheConnection() async throws {
        let (test, first) = try await trying()
        let leaving = Task { await test.messaging.enterBackground() }
        await settle()

        test.messaging.enterForeground()
        await leaving.value
        test.transport(0).answerTo = { _ in .accepted }
        test.transport(0).answer(first, .accepted)
        await test.wait { (try? test.statuses()["m2"]) == .sent }

        #expect(test.connection.state == .open)
        #expect(test.made.count == 1)
        #expect(test.transport(0).disconnects.isEmpty)
    }

    /// The first time of leaving must not close the connection while the second is still finishing.
    @Test func backgroundAgainWhileFinishing_closesOnceTheTryIsDone() async throws {
        let (test, first) = try await trying()
        let earlier = Task { await test.messaging.enterBackground() }
        await settle()
        test.messaging.enterForeground()
        let later = Task { await test.messaging.enterBackground() }
        await earlier.value
        await settle()
        #expect(test.connection.state == .open)

        test.transport(0).answer(first, .accepted)
        await later.value

        #expect(test.connection.state == .closed)
        #expect(try test.statuses() == ["m1": .sent, "m2": .sending])
    }

    @Test func inTheBackground_nothingIsFetchedOrConfirmed() async throws {
        let sync = GatedSync()
        let test = try Scenario(backlog: sync)
        await test.open()
        await sync.started.wait(for: 1)

        await test.messaging.enterBackground()
        await test.passAMinute()

        #expect(sync.started.count == 1)
        #expect(!test.messaging.showsConnecting)
        await test.open()
        await sync.started.wait(for: 2)
    }

    /// Cloak's front again while it waits before the next attempt.
    @Test func inFrontAgain_connectsAtOnce() async throws {
        let test = try Scenario([ScriptedTransport(failures: 1)])
        test.messaging.enterForeground()
        await test.wait { test.connection.nextAttempt != nil }

        await test.open()

        #expect(test.made.count == 2)
        #expect(test.clock.now.offset == .zero)
    }

    @Test func storeUnreadableOnComingToTheFront_connectsAllTheSame() async throws {
        let test = try Scenario()
        test.store.failing = [.queued]

        await test.open()

        #expect(test.connection.state == .open)
    }

    // MARK: - Signing in again

    @Test func endedSignIn_messagesStayWaiting() async throws {
        let tokens = EndingSignIn()
        let test = try Scenario((0..<20).map { _ in ScriptedTransport(refusing: ["first"]) }, tokens: tokens)
        test.messaging.enterForeground()
        let id = try test.add("m1")

        await test.passAMinute()

        #expect(test.queue.state(of: id) == .waiting)
        #expect(try test.store.stored.queued().map(\.tries) == [0])
        #expect(test.connection.state == .closed)

        let time = test.clock.now
        tokens.signInAgain()
        test.messaging.signedInAgain()
        await test.wait { (try? test.stored().first?.status) == .sent }
        #expect(test.clock.now == time)
    }

    /// The fetch under way can be the ended sign-in's, about to fail, so it does not count.
    @Test("spec:sign-in-session/signing-in-again-catches-up")
    func signedInAgainDuringAFetch_fetchesOnceMoreAfterIt() async throws {
        let sync = GatedSync([.unreachable], gated: true)
        let test = try Scenario(backlog: sync)
        await test.open()
        await sync.started.wait(for: 1)

        test.messaging.signedInAgain()
        await settle()
        #expect(sync.started.count == 1)
        sync.release()
        await sync.started.wait(for: 2)
        sync.release()
        await test.wait { test.events.count == 2 }

        #expect(sync.mostAtOnce == 1)
        #expect(test.clock.now.offset == .zero)
        #expect(!test.sync.isFailing)
        #expect(test.made.count == 1)
    }

    // MARK: - Signing out

    @Test func signOut_stopsEverything() async throws {
        let phone = try ReceivingPhone()
        let test = try Scenario([ScriptedTransport(receipt: nil)], database: phone.alice.database,
                                receiver: phone.receiver)
        await test.open()
        test.saved.holdNext()
        await test.deliver(MessageEnvelope(try phone.bobWrites("hello", id: "h1")))
        await test.pass { test.saved.calls.count == 1 }
        try test.add("m1")
        await test.transport(0).writes.wait(for: 1)
        let late = MessageEnvelope(try phone.bobWrites("late", id: "late"))
        test.transport(0).drop()
        await test.wait { test.connection.nextAttempt != nil }
        try test.add("m2")
        let (rows, writes, events) = (try test.stored(), test.store.writes, test.events)
        #expect(rows.count == 3)

        test.messaging.end()
        #expect(test.clock.sleeping == 0)
        test.saved.answer()
        test.transport(0).deliver(late)
        test.network.comeBack()
        test.messaging.enterForeground()
        test.messaging.signedInAgain()
        test.messaging.confirmationsAdded()
        await test.messaging.refresh()
        await test.messaging.enterBackground()
        await test.passAMinute()

        #expect(test.made.count == 1)
        #expect(test.saved.calls.count == 1)
        #expect(try test.stored() == rows)
        #expect(test.store.writes == writes)
        #expect(test.events == events)
        #expect(try phone.confirmations.pendingIds() == ["h1"])
    }

    @Test func signOutDuringAKeyFetch_theKeysAreNotUsed() async throws {
        let server = HeldKeyServer()
        let sessions = CountingSessions(exists: false)
        let test = try Scenario(keys: .init(crypto: ReadableCrypto(), bundles: server, sessions: sessions))
        await test.open()
        try test.add("m1")
        await server.fetches.wait(for: 1)
        let attempt = test.queue.currentTry(to: "bob")

        test.messaging.end()
        server.answer()
        await attempt?.value

        #expect(sessions.established == 0)
        #expect(test.transport(0).writes.isEmpty)
        #expect(try test.stored().map(\.status) == [.sending])
    }

    /// Frames that had arrived but were not handled yet.
    @Test func signOutWithFramesWaiting_noneIsStored() async throws {
        let test = try Scenario()
        await test.open()
        for id in ["a", "b"] { test.transport(0).deliver(try .readable(id, id: id)) }

        test.messaging.end()
        await test.passAMinute()

        #expect(try test.stored().isEmpty)
    }

    /// Whatever kept them alive could still act for the account that has gone.
    @Test func signedOut_nothingIsKept() async throws {
        var test: Scenario? = try Scenario()
        await test?.open()
        try test?.add("m1")
        weak let messaging = test?.messaging
        weak let connection = test?.connection
        weak let queue = test?.queue
        weak let sync = test?.sync

        test?.messaging.end()
        test = nil
        for _ in 0..<1000 where messaging != nil || connection != nil || queue != nil || sync != nil {
            await Task.yield()
        }

        #expect(messaging == nil)
        #expect(connection == nil)
        #expect(queue == nil)
        #expect(sync == nil)
    }
}
