import Foundation
import GRDB
import Testing
@testable import Cloak

/// Tests for `ConversationListViewModel`: mapping local history into list rows, and what it says after each fetch. How
/// it follows single messages is in `ConversationListLiveTests`.
@Suite(.timeLimit(.minutes(1))) @MainActor struct ConversationListViewModelTests {
    /// The open list over a backlog.
    private func openList(
        _ backlog: any BacklogSyncing, repository: (any MessageRepository)? = nil
    ) throws -> (list: ConversationListViewModel, test: MessagingScenario) {
        let test = try MessagingScenario(backlog: backlog)
        return (test.openList(repository: repository), test)
    }

    @Test func loadMapsLatestPerConversation() throws {
        let test = try MessagingScenario()
        try test.save("newest", at: 20)
        let model = test.makeList()

        model.load()

        #expect(model.conversations.first?.lastMessage == "newest")
        #expect(model.conversations.first?.peerSub == "bob")
    }

    @Test("spec:message-history/conversations-are-newest-first")
    func loadOrdersConversationsNewestConversationFirst() throws {
        let test = try MessagingScenario()
        try test.save("older-convo", at: 10, with: "bob")
        try test.save("newer-convo", at: 50, with: "carol")
        let model = test.makeList()

        model.load()

        #expect(model.conversations.map(\.peerSub) == ["carol", "bob"])
    }

    @Test("spec:message-history/read-failure-is-surfaced")
    func loadSurfacesRepositoryErrorInsteadOfEmptyingSilently() throws {
        let model = try MessagingScenario().makeList(repository: ThrowingRepository())

        model.load()

        #expect(model.conversations.isEmpty)
        #expect(model.error != nil)
    }

    @Test func loadClearsErrorAfterASubsequentSuccessfulLoad() throws {
        let model = try MessagingScenario().makeList(repository: FlakyRepository(failFirstNCalls: 1))

        model.load()
        #expect(model.error != nil)

        model.load()

        #expect(model.error == nil)
        #expect(model.conversations.first?.conversationId == "cA")
    }

    @Test func fetchedMessages_appearInTheList() async throws {
        let database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
        let receiver = FakeMessageReceiver(try GRDBMessageRepository(database: database))
        let backlog = ServedBacklog()
        backlog.messages = [try .readable("arrived while away", id: "z1")]
        let test = try MessagingScenario(
            database: database, receiver: receiver, backlog: backlog.sync(to: receiver, in: database))
        let model = test.makeList()
        model.open()
        #expect(model.conversations.isEmpty)

        await test.fetch()

        #expect(model.conversations.map(\.lastMessage) == ["arrived while away"])
    }

    /// A backlog that cannot be saved is stuck: nothing behind it can arrive. The list keeps rendering from local
    /// history, so without a word the user sees a plausible-looking but silently-truncated inbox.
    @Test("spec:message-history/persist-failure-stops-sync")
    func blockedSync_saysSavingFailed() async throws {
        let (model, test) = try openList(GatedSync([.blocked, .unreachable]))
        #expect(!model.showsSavingFailure)

        await test.fetch()
        #expect(model.showsSavingFailure)
        #expect(String(localized: ConversationListViewModel.savingFailure)
            == "Couldn't save new messages on this iPhone. Cloak will keep trying.")

        // Says nothing about saving.
        await model.refresh()
        #expect(model.showsSavingFailure)
        await model.refresh()
        #expect(!model.showsSavingFailure)
    }

    @Test func liveMessageNotSaved_saysSavingFailed_atOnce() async throws {
        let phone = try ReceivingPhone()
        let test = try MessagingScenario(database: phone.alice.database, receiver: phone.receiver)
        let model = test.openList()
        await test.open()
        await test.sync.run?.value
        try phone.refuse("INSERT ON message")

        await test.deliver(MessageEnvelope(try phone.bobWrites("hello")))

        #expect(model.showsSavingFailure)
        #expect(model.unopenedNotice == nil)
    }

    /// Being offline is no error of the list: fetching goes on by itself.
    @Test func unreachableServer_isNoError() async throws {
        let (model, test) = try openList(GatedSync([.unreachable]))

        await test.fetch()

        #expect(model.error == nil)
        #expect(!model.showsSavingFailure)
    }

    /// A repository read failure makes the whole list untrustworthy, so it must not be masked by a
    /// sync message about missing *new* messages.
    @Test func repositoryReadFailure_isNotMaskedByASyncOutcome() async throws {
        let (model, test) = try openList(GatedSync([.blocked]), repository: ThrowingRepository())

        await test.fetch()

        #expect(model.error == ConversationListViewModel.readFailureMessage)
    }
}

// MARK: - The mark of an unsent message

extension ConversationListViewModelTests {
    private func marks(_ test: MessagingScenario) -> [Bool] { test.openList().conversations.map(\.isNotSent) }

    @Test("spec:message-history/unsent-latest-message-is-marked", arguments: [MessageStatus.failed, .rejected])
    func latestNotSent_rowIsMarked(status: MessageStatus) throws {
        let test = try MessagingScenario()
        try test.save("reply", at: 10)
        try test.save("lost", at: 20, isMine: true, status: status)

        #expect(marks(test) == [true])
        #expect(test.openList().conversations.map(\.lastMessage) == ["lost"])
    }

    @Test func failedMessageThenSentOne_rowIsNotMarked() throws {
        let test = try MessagingScenario()
        try test.save("lost", at: 10, isMine: true, status: .failed)
        try test.save("arrived", at: 20, isMine: true, status: .sent)

        #expect(marks(test) == [false])
    }

    /// Right after launch the queue knows nothing yet of the first.
    @Test func latestStillToBeSent_rowIsNotMarked() throws {
        let test = try MessagingScenario()
        try test.save("stored as sending", at: 10, isMine: true, status: .sending)
        try test.add("waits", to: "carol")

        #expect(marks(test) == [false, false])
    }

    @Test func latestIsRejected_whileTheListIsOpen_marksTheRow() async throws {
        let test = try MessagingScenario([ScriptedTransport(receipt: .rejected)])
        let list = test.openList()
        await test.open()

        try test.add("refused")
        await test.wait { list.conversations.first?.isNotSent == true }

        #expect(list.conversations.map(\.lastMessage) == ["refused"])
    }

    /// The store still has it as being sent.
    @Test func resultNotSavedYet_marksTheRow() async throws {
        let test = try MessagingScenario([ScriptedTransport(receipt: .rejected)])
        test.store.failing = [.finish]
        await test.open()

        try test.add("refused")
        await test.wait { marks(test) == [true] }

        #expect(try test.stored().map(\.status) == [.sending])
    }
}

// MARK: - Messages from before a reinstall

extension ConversationListViewModelTests {
    private static let earlierMessages = "Messages from before you signed in on this iPhone can't be shown here."

    @Test("spec:message-history/earlier-messages-are-explained-once")
    func earlierMessages_areExplainedOnce() async throws {
        let phone = try ReinstalledPhone()
        let (model, test) = try phone.launch(serving: [
            .success(phone.page("m1", hasMore: true, hasEarlier: true)),
            .success(phone.page("m2", hasEarlier: true)),
            .success(phone.page(hasEarlier: true))
        ])
        #expect(model.notice == nil)

        await test.fetch()
        #expect(model.notice == Self.earlierMessages)
        #expect(model.error == nil)

        await test.fetch()
        model.load()
        #expect(model.notice == Self.earlierMessages)

        let (relaunched, relaunchedTest) = try phone.launch(serving: [.success(phone.page(hasEarlier: true))])
        await relaunchedTest.fetch()
        #expect(relaunched.notice == nil)
    }

    enum Interruption: CaseIterable { case unreachable, blocked, noProgress }

    /// Whatever the first sync got through, and although the app is opened again before the one that completes.
    @Test(arguments: Interruption.allCases)
    func earlierMessages_notExplained_untilASyncReachesTheEnd(interruption: Interruption) async throws {
        let phone = try ReinstalledPhone()
        let (interrupted, interruptedTest) = switch interruption {
        case .unreachable:
            try phone.launch(serving: [
                .success(phone.page("m1", hasMore: true, hasEarlier: true)), .failure(URLError(.notConnectedToInternet))
            ])
        case .blocked:
            try phone.launch(serving: [.success(phone.page("m1", hasEarlier: true))], failingSaves: 1)
        case .noProgress:
            try phone.launch(serving: [.success(phone.page(hasMore: true, hasEarlier: true))])
        }
        await interruptedTest.fetch()
        #expect(interrupted.notice == nil)
        #expect(interrupted.showsSavingFailure == (interruption == .blocked))

        let (relaunched, relaunchedTest) = try phone.launch(serving: [.success(phone.page("m2", hasEarlier: true))])
        await relaunchedTest.fetch()

        #expect(relaunched.notice == Self.earlierMessages)
    }

    @Test func updatedInstall_withACursor_isNotToldAboutEarlierMessages() async throws {
        let phone = try ReinstalledPhone()
        try await phone.database.write {
            try $0.execute(sql: """
                CREATE TABLE backlog_cursor(id INTEGER PRIMARY KEY CHECK (id = 1), cursor TEXT NOT NULL);
                INSERT INTO backlog_cursor(id, cursor) VALUES (1, 'cur-1');
                """)
        }
        let (model, test) = try phone.launch(serving: [.success(phone.page("m2", hasEarlier: true))])

        await test.fetch()

        #expect(model.conversations.count == 1)
        #expect(model.notice == nil)
    }

    /// The last page's answer counts, and it settles the matter also when there are none.
    @Test func noEarlierMessagesAtTheEndOfTheFirstSync_areNeverExplainedLater() async throws {
        let phone = try ReinstalledPhone()
        let (model, test) = try phone.launch(serving: [
            .success(phone.page("m1", hasMore: true, hasEarlier: true)), .success(phone.page("m2")),
            .success(phone.page(hasEarlier: true))
        ])

        await test.fetch()
        #expect(model.notice == nil)
        await test.fetch()
        #expect(model.notice == nil)
    }
}

// MARK: - Test doubles

/// The encrypted database of a phone on which Cloak was installed again. Each launch opens its stores anew.
private struct ReinstalledPhone {
    let database: DatabaseQueue

    init() throws {
        database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
    }

    /// The content of every message, as ``FakeMessageReceiver`` reads it.
    private static let readable = Data(#"{"sentAt":5000,"text":"hello"}"#.utf8).base64EncodedString()

    func page(_ messageIds: String..., hasMore: Bool = false, hasEarlier: Bool = false) -> BacklogPage {
        BacklogPage(
            messages: messageIds.map {
                BacklogMessage(
                    messageId: $0, fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: .normal,
                    conversationId: "c", ciphertext: Self.readable, cursor: $0)
            },
            hasMore: hasMore, hasMessagesForEarlierKeys: hasEarlier)
    }

    /// - Parameter failingSaves: how many of the first attempts to store a message fail.
    @MainActor
    func launch(
        serving pages: [Result<BacklogPage, any Error>], failingSaves: Int = 0
    ) throws -> (list: ConversationListViewModel, test: MessagingScenario) {
        let receiver = FakeMessageReceiver(FlakySaveRepository(
            wrapping: try GRDBMessageRepository(database: database), failures: failingSaves))
        let test = try MessagingScenario(database: database, receiver: receiver, backlog: BacklogSync(
            client: PagesClient(pages), receiver: receiver, cursor: try GRDBBacklogCursor(database: database),
            confirmations: GRDBConfirmationStore(database: database), expiry: GRDBExpiryStore(database: database),
            tokens: FakeAccessTokens()))
        return (test.openList(), test)
    }
}

/// Answers each fetch with the next result, then with an empty last page.
private actor PagesClient: MessageHistoryClient {
    private var pages: [Result<BacklogPage, any Error>]

    init(_ pages: [Result<BacklogPage, any Error>]) { self.pages = pages }

    func fetchHistory(cursor: String?, limit: Int, accessToken: String) async throws -> BacklogPage {
        guard !pages.isEmpty else { return BacklogPage(messages: [], hasMore: false) }
        return try pages.removeFirst().get()
    }
}

/// Always fails `latestPerConversation()` — proves a read failure surfaces on `error` rather than
/// silently rendering as an empty conversation list.
private struct ThrowingRepository: MessageRepository {
    struct ReadFailure: Error {}

    func save(_ message: StoredMessage) throws {}
    func contains(messageId: String) throws -> Bool { false }
    func loadThread(conversationId: String) throws -> [StoredMessage] { [] }
    func latestPerConversation() throws -> [StoredMessage] { throw ReadFailure() }
}

/// Throws `latestPerConversation()` for the first `failFirstNCalls` calls, then succeeds — stands in
/// for a transient failure that recovers, proving `error` gets cleared on the subsequent success.
private final class FlakyRepository: MessageRepository, @unchecked Sendable {
    private struct ReadFailure: Error {}

    private let failFirstNCalls: Int
    private var callCount = 0

    init(failFirstNCalls: Int) {
        self.failFirstNCalls = failFirstNCalls
    }

    func save(_ message: StoredMessage) throws {}
    func contains(messageId: String) throws -> Bool { false }
    func loadThread(conversationId: String) throws -> [StoredMessage] { [] }

    func latestPerConversation() throws -> [StoredMessage] {
        callCount += 1
        if callCount <= failFirstNCalls {
            throw ReadFailure()
        }
        return [StoredMessage(
            messageId: "a1", conversationId: "cA", peerSub: "bob",
            isMine: false, sentAt: Date(timeIntervalSince1970: 10), body: "recovered", status: .sent)]
    }
}
