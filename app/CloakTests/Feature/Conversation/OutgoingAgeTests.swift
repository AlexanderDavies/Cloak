import Foundation
import Testing
@testable import Cloak

private typealias Scenario = OutgoingScenario

/// The 24 hours, and trying again by hand. The suite itself is in `OutgoingRetryTests.swift`; these are apart to keep
/// it within the length limit.
extension OutgoingRetryTests {
    private static let day = Duration.seconds(24 * 60 * 60)

    // MARK: - 24 hours

    @Test("spec:messaging/message-expires-after-24-hours", arguments: [true, false])
    func waiting24Hours_isNotSent(isOpen: Bool) async throws {
        var test = try Scenario()
        let first = try test.add("m1")
        await test.waitUntilAsleep(1)
        test.clock.advance(by: .seconds(60))
        let second = try test.add("m2")
        if isOpen {
            test.clock.advance(by: Self.day - .seconds(60) - .milliseconds(1))
            #expect(test.clock.sleeping == 1)
            #expect(test.queue.state(of: first) == .waiting)
            test.clock.advance(by: .milliseconds(1))
            await test.wait(for: "m1 failed")
            #expect(test.queue.state(of: second) == .waiting)
            await test.waitUntilAsleep(1)
            test.clock.advance(by: .seconds(60))
            await test.wait(for: "m2 failed")
        } else {
            test.queue.end()
            test = try Scenario(store: test.store)
            test.clockShift = 24 * 60 * 60 + 60
            try test.queue.resume()
        }

        #expect(test.reports.suffix(2) == ["m1 failed", "m2 failed"])
        #expect(test.status(first) == .failed)
        #expect(test.status(second) == .failed)
        test.queue.connectionOpened()
        #expect(test.queue.currentTry(to: "bob") == nil)
    }

    /// Not only the first message of a contact, which is being tried here.
    @Test func behindATriedMessage_24HoursCountToo() async throws {
        let test = try Scenario()
        let first = try test.add("m1")
        let second = try test.add("m2")
        // The user moved the clock back before the first one was sent again.
        test.clock.advance(by: Self.day)
        await test.wait(for: "m2 failed")
        try test.queue.tryAgain(first)
        test.clockShift = -60
        try test.queue.tryAgain(second)
        test.link.answer = { _ in nil }
        test.queue.connectionOpened()
        await test.waitUntilAsleep()

        test.clockShift = 24 * 60 * 60 - 60
        try test.queue.resume()

        #expect(test.status(first) == .sending)
        #expect(test.status(second) == .failed)
    }

    /// The wait for the 24 hours does not notice.
    @Test func clockMovedForward_theOldMessageIsNotSentOnOpening() async throws {
        let test = try Scenario()
        let id = try test.add("m1")
        test.clockShift = 25 * 60 * 60

        test.queue.connectionOpened()

        #expect(test.queue.currentTry(to: "bob") == nil)
        #expect(test.status(id) == .failed)
        #expect(test.reports == ["m1 waiting", "m1 failed"])
    }

    @Test func clockMoved_losesNothing() async throws {
        let test = try Scenario()
        let id = try test.add("m1")
        test.clockShift = 25 * 60 * 60
        try test.queue.resume()
        #expect(test.reports.last == "m1 failed")
        try test.queue.tryAgain(id)

        test.clockShift = 0
        try test.add("m2")
        try test.queue.resume()
        #expect(test.queue.state(of: id) == .waiting)
        test.queue.connectionOpened()
        await test.wait(for: "m2 sent")

        #expect(test.sentTexts == ["m1", "m2"])
    }

    // MARK: - Trying again by hand

    @Test("spec:messaging/user-sends-it-again")
    func tryAgain_movesToTheEnd_withFreshTriesAndTime() async throws {
        let test = try Scenario()
        let first = try await test.addUnanswered()
        await test.pass(untilWrites: 5)
        test.clock.advance(by: .seconds(10))
        await test.wait(for: "m1 failed")
        test.queue.connectionLost(.lost)
        let second = try test.add("m2")
        test.clock.advance(by: .seconds(30))

        try test.queue.tryAgain(first)

        let now = Scenario.start + 100
        #expect(try test.store.queued().map(\.messageId) == [second, first])
        #expect(try test.store.queued().last?.queuedAt == now)
        #expect(test.store.message(first)?.sentAt == now)
        test.link.answer = { $0.content?.text == "m1" ? nil : .accepted }
        test.queue.connectionOpened()
        await test.wait(for: "m2 sent")
        await test.pass(untilWrites: 11)
        #expect(test.link.sent.map(\.messageId).suffix(6) == [second, first, first, first, first, first])
        #expect(test.link.sent.last?.content?.sentAt == now)
        test.clock.advance(by: .seconds(10))
        await test.wait(for: "m1 failed", times: 2)
    }

    @Test func tryAgainTwice_queuesOnce() async throws {
        let test = try Scenario()
        let id = try test.add("m1")
        test.clock.advance(by: Self.day)
        await test.wait(for: "m1 failed")

        try test.queue.tryAgain(id)
        try test.queue.tryAgain(id)
        try test.add("m2")
        test.queue.connectionOpened()
        await test.wait(for: "m2 sent")

        #expect(test.sentTexts == ["m1", "m2"])
        #expect(test.reports.filter { $0 == "m1 waiting" }.count == 2)
    }

    @Test("spec:messaging/automatic-try-keeps-the-time")
    func automaticTry_keepsTheTimeWritten() async throws {
        let test = try Scenario()
        let id = try test.add("m1")
        test.clock.advance(by: .seconds(3_600))
        test.link.answer = { _ in nil }
        test.queue.connectionOpened()
        await test.pass(untilWrites: 2)

        #expect(test.link.sent.map { $0.content?.sentAt } == [Scenario.start, Scenario.start])
        #expect(test.store.message(id)?.sentAt == Scenario.start)
    }
}
