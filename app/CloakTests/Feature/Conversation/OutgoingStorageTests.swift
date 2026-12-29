import Foundation
import Testing
@testable import Cloak

private typealias Scenario = OutgoingScenario

/// The iPhone's storage fails, or the queue ends, while messages are in it.
@Suite(.timeLimit(.minutes(1))) @MainActor struct OutgoingStorageTests {
    @Test func storeWriteFails_onAdd_throws() async throws {
        let test = try Scenario()
        test.queue.connectionOpened()
        test.store.failing = [.enqueue]

        #expect(throws: FlakyOutgoingStore.Failure.self) { try test.add("m1") }
        #expect(test.reports.isEmpty)
        #expect(test.queue.currentTry(to: "bob") == nil)

        test.store.failing = []
        try test.add("m2")
        await test.wait(for: "m2 sent")
        #expect(test.sentTexts == ["m2"])
    }

    /// A new message must not overtake those that could not be read.
    @Test func readFailsAtLaunch_isRepeated_andKeepsTheOrder() async throws {
        let before = try Scenario()
        try before.add("m1")
        before.queue.end()
        let test = try Scenario(store: before.store)
        test.store.failing = [.queued]

        #expect(throws: FlakyOutgoingStore.Failure.self) { try test.queue.resume() }
        #expect(throws: FlakyOutgoingStore.Failure.self) { try test.add("m2") }
        test.queue.connectionOpened()
        #expect(test.queue.currentTry(to: "bob") == nil)
        await test.waitUntilAsleep(1)
        test.store.failing = []
        test.clock.advance(by: .seconds(10))
        await test.wait(for: "m1 sent")

        try test.add("m3")
        await test.wait(for: "m3 sent")
        #expect(test.sentTexts == ["m1", "m3"])
    }

    @Test func outcomeNotSaved_isShown_andSavedLater() async throws {
        let test = try Scenario()
        test.queue.connectionOpened()
        test.store.failing = [.finish]
        let id = try test.add("m1")
        await test.wait(for: "m1 sent")
        #expect(test.status(id) == .sending)
        #expect(test.queue.state(of: id) == .sent)

        try test.queue.resume()
        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.queue.state(of: id) == .sent)
        test.store.failing = []
        try test.queue.resume()

        #expect(test.status(id) == .sent)
        #expect(test.queue.state(of: id) == nil)
        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.sentTexts == ["m1"])
    }

    @Test func outcomeNotSaved_isSavedWithTheNextOne() async throws {
        let test = try Scenario()
        test.queue.connectionOpened()
        test.store.failing = [.finish]
        let ids = try ["m1", "m2"].map { try test.add($0) }
        await test.wait(for: "m2 sent")
        #expect(ids.map(test.status) == [.sending, .sending])

        test.store.failing = []
        let last = try test.add("m3")
        await test.wait(for: "m3 sent")

        #expect((ids + [last]).map(test.status) == [.sent, .sent, .sent])
        #expect(ids.map(test.queue.state) == [nil, nil])
    }

    /// The server keeps one copy, so sending it again is safe.
    @Test func outcomeNeverSaved_isSentAgainAfterARelaunch() async throws {
        let before = try Scenario()
        before.queue.connectionOpened()
        before.store.failing = [.finish]
        let id = try before.add("m1")
        await before.wait(for: "m1 sent")
        before.queue.end()

        before.store.failing = []
        let test = try Scenario(store: before.store)
        try test.queue.resume()
        test.queue.connectionOpened()
        await test.wait(for: "m1 sent")
        #expect(test.link.sent.map(\.messageId) == [id])
        #expect(test.status(id) == .sent)
    }

    @Test func failureNotSaved_canStillBeTriedAgain() async throws {
        let test = try Scenario()
        let id = try test.add("m1")
        test.store.failing = [.finish]
        test.clock.advance(by: .seconds(24 * 60 * 60))
        await test.wait(for: "m1 failed")

        #expect(throws: FlakyOutgoingStore.Failure.self) { try test.queue.tryAgain(id) }
        #expect(test.queue.state(of: id) == .notSent(canTryAgain: true))
        test.store.failing = []
        try test.queue.tryAgain(id)
        test.queue.connectionOpened()
        await test.wait(for: "m1 sent")

        #expect(test.status(id) == .sent)
    }

    /// The message is back in the queue on disk, so it must not be forgotten.
    @Test func readFailsOnTryAgain_isRepeated() async throws {
        let test = try Scenario()
        let id = try test.add("m1")
        test.clock.advance(by: .seconds(24 * 60 * 60))
        await test.wait(for: "m1 failed")
        // Its 24 hours are being waited for when the read fails.
        try test.add("m2", to: "carol")
        test.queue.connectionOpened()
        await test.wait(for: "m2 sent")
        test.store.failing = [.queued]

        try test.queue.tryAgain(id)
        await test.waitUntilAsleep(1)
        test.store.failing = []
        test.clock.advance(by: .seconds(10))

        await test.wait(for: "m1 sent")
    }

    @Test func triesNotSaved_stillEndAfterFive() async throws {
        let test = try Scenario()
        test.link.answer = { _ in nil }
        test.store.failing = [.recordTry]
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await test.pass(untilWrites: 5)

        test.clock.advance(by: .seconds(10))
        await test.wait(for: "m1 failed")

        #expect(test.status(id) == .failed)
    }

    // MARK: - Ending

    enum Moment: CaseIterable {
        case starting, fetchingKeys, writing, awaitingTheReceipt, checking, betweenTries, waiting
    }

    @Test(arguments: Moment.allCases)
    func ended_nothingIsSentOrWritten(moment: Moment) async throws {
        let server = HeldKeyServer()
        let sessions = CountingSessions(exists: moment != .fetchingKeys)
        let test = try Scenario(keys: .init(crypto: ReadableCrypto(), bundles: server, sessions: sessions))
        test.link.answer = { _ in nil }
        test.link.holds = moment == .writing
        if moment != .waiting { test.queue.connectionOpened() }
        let id = try test.add("m1")
        try test.add("m2")
        try await reach(moment, test, server)
        let attempt = test.queue.currentTry(to: "bob")
        #expect((attempt == nil) == (moment == .betweenTries || moment == .waiting))
        let (writes, sent, reports) = (test.store.writes, test.link.sent.count, test.reports)

        test.queue.end()
        #expect(test.clock.sleeping == 0)
        server.answer()
        test.link.release()
        await attempt?.value
        test.queue.handle(MessageReceipt(messageId: id, outcome: .accepted))
        test.queue.connectionLost(.closedByServer)
        test.queue.connectionOpened()
        try test.queue.resume()
        #expect(throws: OutgoingQueue.Ended.self) { try test.add("m3") }
        #expect(throws: OutgoingQueue.Ended.self) { try test.queue.tryAgain(id) }
        await test.queue.finishTries()

        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.store.writes == writes)
        #expect(test.link.sent.count == sent)
        #expect(test.reports == reports)
        #expect(sessions.established == 0)
    }

    private func reach(_ moment: Moment, _ test: Scenario, _ server: HeldKeyServer) async throws {
        switch moment {
        case .starting: break
        case .fetchingKeys: await server.fetches.wait(for: 1)
        case .writing: await test.link.writes.wait(for: 1)
        case .awaitingTheReceipt: await test.waitUntilAsleep()
        case .checking:
            await test.waitUntilAsleep()
            test.link.holds = true
            test.clock.advance(by: .seconds(10))
            await test.link.checks.wait(for: 1)
        case .betweenTries:
            await test.pass(untilWrites: 2)
            test.clock.advance(by: .seconds(10))
            await test.link.checks.wait(for: 2)
            await test.waitUntilAsleep()
        case .waiting: await test.waitUntilAsleep(1)
        }
    }

    @Test func endedWhileFinishing_finishTriesReturns() async throws {
        let test = try Scenario()
        test.link.answer = { _ in nil }
        test.queue.connectionOpened()
        try test.add("m1")
        await test.waitUntilAsleep()
        let finishing = Task { await test.queue.finishTries() }
        await settle()

        test.queue.end()

        await finishing.value
        await test.background.ended.wait(for: 1)
    }
}
