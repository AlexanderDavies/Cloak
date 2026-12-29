import Foundation
import GRDB
import Testing
@testable import Cloak

/// What the conversation list says about messages that couldn't be opened.
@Suite(.timeLimit(.minutes(1))) @MainActor struct UnopenedNoticeTests {
    /// They are gone for good, so the user must be told how many: the count is the only detail that may travel to the
    /// screen.
    @Test("spec:message-history/user-is-told-how-many-were-skipped")
    func list_tellsTheCountOnce() async throws {
        let unopened = FakeUnopenedMessages("a", "b", "c")
        let (list, test) = try openList(GatedSync(), unopened)

        await test.fetch()

        #expect(list.error == "3 messages couldn't be opened on this device and were skipped.")
        #expect(try unopened.untold(from: nil).isEmpty)
        await test.fetch()
        #expect(list.error == nil)
    }

    /// Another error is shown instead, or none, so the user was not told yet.
    @Test(arguments: [BacklogSyncOutcome.blocked, .unreachable])
    func fetchThatDoesNotComplete_leavesThemUntold(outcome: BacklogSyncOutcome) async throws {
        let unopened = FakeUnopenedMessages("a")
        let (list, test) = try openList(GatedSync([outcome]), unopened)

        await test.fetch()
        #expect(try unopened.untold(from: nil).count == 1)

        await test.fetch()
        #expect(list.error == "1 message couldn't be opened on this device and was skipped.")
        #expect(try unopened.untold(from: nil).isEmpty)
    }

    @Test func unopenedInTheSync_showsBesideTheEarlierMessagesNotice() async throws {
        let phone = try ReceivingPhone()
        let bad = try phone.tampered(id: "m1")
        let page = BacklogPage(messages: [BacklogMessage(
            messageId: "m1", fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: bad.type,
            conversationId: "c", ciphertext: bad.ciphertext, cursor: "cur-1")
        ], hasMore: false, hasMessagesForEarlierKeys: true)
        let (list, test) = try openList(BacklogSync(
            client: FakeMessageHistoryClient(pages: [page]), receiver: phone.receiver,
            cursor: try GRDBBacklogCursor(database: phone.alice.database), confirmations: phone.confirmations,
            expiry: GRDBExpiryStore(database: phone.alice.database), tokens: FakeAccessTokens()), phone.unopened)

        await test.fetch()

        #expect(list.notice == "Messages from before you signed in on this iPhone can't be shown here.")
        #expect(list.error == "1 message couldn't be opened on this device and was skipped.")
        #expect(try phone.confirmations.pendingIds() == ["m1"])
    }

    @Test func markingToldFails_showsTheCountAllTheSame() async throws {
        let (list, test) = try openList(GatedSync(), FailingUnopenedStore(readFails: false))

        await test.fetch()

        #expect(list.error == "1 message couldn't be opened on this device and was skipped.")
    }

    @Test func readFails_showsNoCount() async throws {
        let (list, test) = try openList(GatedSync(), FailingUnopenedStore(readFails: true))

        await test.fetch()

        #expect(list.error == nil)
    }

    /// Only then may the server delete them.
    @Test func told_isConfirmed() async throws {
        let phone = try ReceivingPhone()
        _ = try phone.receiver.receive(phone.tampered(id: "bad"))
        let (list, test) = try openList(GatedSync(), phone.unopened, database: phone.alice.database)
        #expect(try phone.confirmations.pendingIds().isEmpty)

        await test.fetch()
        await test.pass { test.saved.calls.count == 1 }

        #expect(list.error == "1 message couldn't be opened on this device and was skipped.")
        #expect(test.saved.requests == [["bad"]])
    }

    private func openList(
        _ sync: any BacklogSyncing, _ unopened: any UnopenedMessageStore, database: DatabaseQueue? = nil
    ) throws -> (list: ConversationListViewModel, test: MessagingScenario) {
        let test = try MessagingScenario(database: database, backlog: sync)
        let list = test.makeList(unopened: unopened)
        list.open()
        return (list, test)
    }
}

/// Holds one unopened message, but fails to read it or to mark it told.
private struct FailingUnopenedStore: UnopenedMessageStore {
    struct Failure: Error {}
    let readFails: Bool

    func untold(from peerSub: String?) throws -> [UnopenedMessage] {
        if readFails { throw Failure() }
        return [UnopenedMessage(messageId: "m1", peerSub: "bob")]
    }
    func markTold(_ messageIds: [String]) throws { throw Failure() }
    func deleteNoticed(before date: Date) throws {}
}
