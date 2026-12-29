import Foundation
import GRDB
import Testing
@testable import Cloak

/// What the user is told of messages that couldn't be opened, and when they count as told: the server then deletes its
/// last copy.
@Suite(.timeLimit(.minutes(1))) @MainActor struct UnopenedNoticeTests {
    private static let one = "1 message couldn't be opened on this device and was skipped."
    private static let two = "2 messages couldn't be opened on this device and were skipped."
    private static let three = "3 messages couldn't be opened on this device and were skipped."

    /// They are gone for good, so the user must be told how many: the count is the only detail that may travel to the
    /// screen.
    @Test("spec:message-history/user-is-told-how-many-were-skipped")
    func list_countsEachUntoldMessageOnce() async throws {
        let phone = try ReceivingPhone()
        let backlog = ServedBacklog()
        backlog.messages = [try .init(phone.tampered(id: "m1")), try .init(phone.tampered(id: "m2"))]
        let test = try MessagingScenario(
            database: phone.alice.database, receiver: phone.receiver,
            backlog: backlog.sync(to: phone.receiver, in: phone.alice.database))
        let list = test.openList()
        #expect(list.unopenedNotice == nil)

        await test.fetch()
        #expect(list.unopenedNotice == Self.two)

        await test.deliver(MessageEnvelope(try phone.tampered(id: "m2")))
        #expect(list.unopenedNotice == Self.two)
        await test.deliver(MessageEnvelope(try phone.tampered(id: "m3")))
        #expect(list.unopenedNotice == Self.three)

        await test.pass(.seconds(1))
        list.screenLeft()
        list.screenChanged(isInFront: true)
        #expect(list.unopenedNotice == nil)
    }

    @Test("spec:message-history/unopened-message-is-confirmed-after-telling")
    func unopened_isConfirmedOnlyOnceShown() async throws {
        let phone = try ReceivingPhone()
        let test = try MessagingScenario(database: phone.alice.database, receiver: phone.receiver)
        let list = test.makeList()
        list.open()
        await test.open()

        await test.deliver(MessageEnvelope(try phone.tampered(id: "bad")))
        await test.passAMinute()
        #expect(list.unopenedNotice == nil)
        #expect(test.saved.calls.isEmpty)

        list.screenChanged(isInFront: true)
        list.unopenedNoticeChanged(isVisible: true)
        #expect(list.unopenedNotice == Self.one)
        #expect(try test.confirmations.pendingIds().isEmpty)
        await test.pass { test.saved.calls.count == 1 }
        #expect(test.saved.requests == [["bad"]])
    }

    // MARK: - In front

    @Test("spec:message-history/locked-screen-does-not-count-as-told")
    func lockedScreen_doesNotCountAsTold() async throws {
        let app = SessionScenario(saved: .fake(sub: "alice"), owners: FakeDeviceOwnerStore(owner: "alice"))
        await app.model.launch()
        let test = try MessagingScenario()
        test.isAppInFront = { app.model.isStageInFront }
        // Still told that it is in front, as when the lock comes before the next frame.
        let (list, chat) = (test.openList(), test.openChat())

        try test.receiveUnopenable("bad")
        await test.fetch()
        #expect(app.lock.isLocked)
        #expect(list.unopenedNotice == nil)
        #expect(chat.unopenedNotice == nil)
        #expect(try test.untoldIds() == ["bad"])
        #expect(try test.confirmations.pendingIds().isEmpty)

        await app.activate(app.lock)
        list.screenChanged(isInFront: true)
        #expect(list.unopenedNotice == Self.one)
        await test.pass(.seconds(1))
        #expect(try test.confirmations.pendingIds() == ["bad"])
    }

    @Test func signInScreenOnTop_doesNotCountAsTold() async throws {
        let app = SessionScenario()
        await app.model.launch()
        await app.activate(app.lock)
        #expect(app.model.showsSignIn)
        #expect(!app.model.hidesContent)
        let test = try MessagingScenario()
        test.isAppInFront = { app.model.isStageInFront }
        let (list, chat) = (test.openList(), test.openChat())

        try test.receiveUnopenable("bad")
        #expect(list.unopenedNotice == nil)
        #expect(chat.unopenedNotice == nil)
        #expect(try test.untoldIds() == ["bad"])

        await app.model.signedIn(.fake(sub: "alice"))
        list.screenChanged(isInFront: true)
        #expect(list.unopenedNotice == Self.one)
        await test.pass(.seconds(1))
        #expect(try test.untoldIds().isEmpty)
    }

    /// The user looks away in the moment it comes, and still finds it afterwards.
    @Test func appCoveredAfterTelling_keepsTheNotice() async throws {
        let test = try MessagingScenario()
        let list = test.openList()
        try test.receiveUnopenable("m1")
        await test.pass(.seconds(1))

        list.screenChanged(isInFront: false)
        try test.receiveUnopenable("m2")
        #expect(list.unopenedNotice == Self.one)
        #expect(try test.untoldIds() == ["m2"])

        list.screenChanged(isInFront: true)
        #expect(list.unopenedNotice == Self.two)
        await test.pass(.seconds(1))
        #expect(try test.untoldIds().isEmpty)
    }

    // MARK: - What is told

    @Test func noticeStaysUntilTheScreenIsLeft() async throws {
        let sync = GatedSync()
        let test = try MessagingScenario(backlog: sync)
        let list = test.openList()
        try test.receiveUnopenable("m1")
        await test.open()

        // The second fetch comes 4 seconds after the first.
        await test.pass { sync.started.count == 2 }
        await test.sync.run?.value
        #expect(list.unopenedNotice == Self.one)
        try test.receiveUnopenable("m2")
        #expect(list.unopenedNotice == Self.two)

        list.screenChanged(isInFront: false)
        list.screenLeft()
        #expect(list.unopenedNotice == nil)
    }

    @Test func toldInTheChat_isNotRepeatedInTheList() async throws {
        let test = try MessagingScenario()
        let list = test.openList()
        list.screenChanged(isInFront: false)
        try test.receiveUnopenable("b1", "b2", from: "bob")
        try test.receiveUnopenable("c1", from: "carol")

        let chat = test.openChat(with: "bob")
        #expect(chat.unopenedNotice == Self.two)
        await test.pass(.seconds(1))
        #expect(try test.untoldIds() == ["c1"])
        #expect(try test.confirmations.pendingIds() == ["b1", "b2"])

        list.screenChanged(isInFront: true)
        #expect(list.unopenedNotice == Self.one)
        await test.pass(.seconds(1))
        #expect(try test.untoldIds().isEmpty)
        #expect(test.openChat(with: "carol").unopenedNotice == nil)
    }

    /// The count on the screen did not include it.
    @Test func messageRecordedWhileTelling_isNotTold() async throws {
        let test = try MessagingScenario()
        let list = test.openList(unopened: LateArrival(base: test.unopened) { try test.record("late") })

        try test.receiveUnopenable("first")
        await test.pass(.seconds(1))

        #expect(list.unopenedNotice == Self.one)
        #expect(try test.untoldIds() == ["late"])
        #expect(try test.confirmations.pendingIds() == ["first"])
    }

    // MARK: - A failing store

    @Test func markingToldFails_keepsTheNotice_confirmsNothing_andIsTriedAgain() async throws {
        let test = try MessagingScenario()
        let list = test.openList()
        await test.open()
        try await test.database.write {
            try $0.execute(sql: """
                CREATE TRIGGER refuse BEFORE UPDATE ON unopened_message BEGIN SELECT RAISE(ABORT, 'refused'); END
                """)
        }

        try test.receiveUnopenable("bad")
        await test.passAMinute()
        #expect(list.unopenedNotice == Self.one)
        #expect(test.saved.calls.isEmpty)
        #expect(try test.untoldIds() == ["bad"])

        try await test.database.write { try $0.execute(sql: "DROP TRIGGER refuse") }
        await list.refresh()
        #expect(list.unopenedNotice == Self.one)
        await test.pass { test.saved.calls.count == 1 }
        #expect(test.saved.requests == [["bad"]])
    }

    @Test func readFails_showsNoCount() async throws {
        let test = try MessagingScenario()
        let list = test.openList(unopened: UnreadableUnopenedStore())

        await test.fetch()

        #expect(list.unopenedNotice == nil)
    }

    // MARK: - Beside other texts

    /// Each has its own line, so none hides that messages were lost.
    @Test func unopenedInASyncThatDidNotSave_showsBesideTheFailure() async throws {
        let test = try MessagingScenario(backlog: GatedSync([.blocked]))
        let list = test.openList()
        try test.receiveUnopenable("bad")

        await test.fetch()

        #expect(list.showsSavingFailure)
        #expect(list.unopenedNotice == Self.one)
    }

    @Test func unopenedInTheSync_showsBesideTheEarlierMessagesNotice() async throws {
        let phone = try ReceivingPhone()
        let page = BacklogPage(
            messages: [BacklogMessage(try phone.tampered(id: "m1"))], hasMore: false, hasMessagesForEarlierKeys: true)
        let test = try MessagingScenario(database: phone.alice.database, backlog: BacklogSync(
            client: FakeMessageHistoryClient(pages: [page]), receiver: phone.receiver,
            cursor: try GRDBBacklogCursor(database: phone.alice.database), confirmations: phone.confirmations,
            expiry: GRDBExpiryStore(database: phone.alice.database), tokens: FakeAccessTokens()))
        let list = test.openList()

        await test.fetch()

        #expect(list.notice == "Messages from before you signed in on this iPhone can't be shown here.")
        #expect(list.unopenedNotice == Self.one)
        await test.pass(.seconds(1))
        await test.pass { test.saved.calls.count == 1 }
        #expect(test.saved.requests == [["m1"]])
    }

    // MARK: - Old records

    /// Deleting them earlier would lose the ones the user was never told of without a word.
    @Test func recordsOlderThan30Days_areDeletedOnlyAfterTheFirstTelling_onceForEachLaunch() async throws {
        let test = try longAfter()
        try test.record("old", daysAgo: 31)
        try test.record("kept", daysAgo: 29)
        let list = test.makeList()
        list.open()
        #expect(try test.recordedIds() == ["old", "kept"])

        list.screenChanged(isInFront: true)
        #expect(list.unopenedNotice == Self.two)
        await test.pass(.seconds(3))
        #expect(try test.recordedIds() == ["old", "kept"])

        list.unopenedNoticeChanged(isVisible: true)
        await test.pass(.seconds(1))
        #expect(try test.recordedIds() == ["kept"])
        #expect(try test.confirmations.pendingIds() == ["old", "kept"])

        try test.record("another", daysAgo: 31)
        try test.unopened.markTold(["another"])
        list.screenChanged(isInFront: true)
        #expect(try test.recordedIds() == ["kept", "another"])
    }

    @Test func nothingToTell_deletesOldRecordsOnceInFront() throws {
        let test = try longAfter()
        try test.record("old", daysAgo: 31)
        try test.unopened.markTold(["old"])
        let list = test.makeList()
        list.open()
        #expect(try test.recordedIds() == ["old"])

        list.screenChanged(isInFront: true)

        #expect(try test.recordedIds().isEmpty)
    }

    @Test func markingToldFails_deletesNoOldRecords() async throws {
        let test = try longAfter()
        try test.record("old", daysAgo: 31)
        try await test.database.write {
            try $0.execute(sql: """
                CREATE TRIGGER refuse BEFORE UPDATE ON unopened_message BEGIN SELECT RAISE(ABORT, 'refused'); END
                """)
        }

        let list = test.openList()
        await test.pass(.seconds(1))

        #expect(list.unopenedNotice == Self.one)
        #expect(try test.recordedIds() == ["old"])
    }

    /// The scenario's own start is in 1970, before which nothing can be 31 days old.
    private func longAfter() throws -> MessagingScenario {
        try MessagingScenario(start: Date(timeIntervalSince1970: 100 * 24 * 60 * 60))
    }
}

private extension MessagingScenario {
    /// Told or not, in the order they were recorded.
    func recordedIds() throws -> [String] {
        try database.read { try String.fetchAll($0, sql: "SELECT message_id FROM unopened_message ORDER BY rowid") }
    }

    /// Without telling the screens.
    func record(_ id: String, daysAgo: Double = 0) throws {
        try database.write { conn in
            _ = try UnopenedRows.note(
                UnopenedMessage(messageId: id, peerSub: "bob"), at: now().addingTimeInterval(-daysAgo * 86_400),
                in: conn)
        }
    }
}

/// The real store, in which another message is recorded just after it was read.
private struct LateArrival: UnopenedMessageStore {
    let base: GRDBUnopenedMessageStore
    let arrive: @MainActor @Sendable () throws -> Void

    func untold(from peerSub: String?) throws -> [UnopenedMessage] {
        let untold = try base.untold(from: peerSub)
        // Only a screen's view model reads it, on the main actor.
        if !untold.isEmpty { try MainActor.assumeIsolated { try arrive() } }
        return untold
    }
    func markTold(_ messageIds: [String]) throws { try base.markTold(messageIds) }
    func deleteNoticed(before date: Date) throws {}
}

private struct UnreadableUnopenedStore: UnopenedMessageStore {
    struct Failure: Error {}

    func untold(from peerSub: String?) throws -> [UnopenedMessage] { throw Failure() }
    func markTold(_ messageIds: [String]) throws {}
    func deleteNoticed(before date: Date) throws { throw Failure() }
}
