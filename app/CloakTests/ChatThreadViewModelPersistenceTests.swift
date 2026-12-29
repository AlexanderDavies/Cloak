import Foundation
import Testing
@testable import Cloak

/// What the chat stores and reads back, and the order it shows. The messages' content stays readable here; real Signal
/// messages are in `ChatThreadViewModelTests`.
@Suite(.timeLimit(.minutes(1))) @MainActor struct ChatThreadViewModelPersistenceTests {
    private let test: MessagingScenario

    init() throws { test = try MessagingScenario() }

    @Test("spec:message-history/thread-is-restored-from-the-store")
    func opened_showsTheStoredThread() throws {
        try test.save("earlier", at: 1)
        try test.save("carol's", at: 2, with: "carol")

        #expect(test.openChat().bubbles.map(\.text) == ["earlier"])
    }

    @Test func sentMessage_isStored_thenMarkedSent() async throws {
        let chat = test.openChat()

        #expect(chat.send("hi"))
        #expect(chat.bubbles.map(\.state) == [.waiting])
        #expect(try test.stored().map(\.status) == [.sending])
        await test.open()
        await test.wait { chat.bubbles.last?.state == .sent }

        #expect(chat.error == nil)
        let stored = try #require(try test.stored().first)
        #expect(stored.body == "hi")
        #expect(stored.isMine)
        #expect(stored.status == .sent)
    }

    /// The server returns ids in lower case, so that is the one form a new message is given.
    @Test func newMessage_hasALowercaseId() throws {
        test.openChat().send("hi")

        let id = try #require(try test.stored().first?.messageId)
        #expect(UUID(uuidString: id) != nil)
        #expect(id == id.lowercased())
    }

    /// Nothing is lost: the view keeps the text when this says that it was not saved.
    @Test func messageThatCannotBeSaved_isNotSent_andShowsTheError() async throws {
        await test.open()
        let chat = test.openChat()
        test.store.failing = [.enqueue]

        #expect(!chat.send("hi"))

        #expect(chat.error == "Your message couldn't be sent.")
        #expect(chat.bubbles.isEmpty)
        #expect(test.transport(0).writes.isEmpty)
        test.store.failing = []
        #expect(chat.send("hi"))
        #expect(chat.error == nil)
    }

    /// Over an open connection it has its result before the queue has finished adding it.
    @Test(arguments: [true, false])
    func tooLongText_isShownAsRejectedAtOnce(resultIsSaved: Bool) async throws {
        await test.open()
        let chat = test.openChat()
        if !resultIsSaved { test.store.failing = [.finish] }

        #expect(chat.send(String(repeating: "a", count: MessageContent.maximumSize)))

        #expect(chat.bubbles.map(\.state) == [.notSent(canTryAgain: false)])
        #expect(try test.stored().map(\.status) == [resultIsSaved ? .rejected : .sending])
        #expect(test.openChat().bubbles.map(\.state) == [.notSent(canTryAgain: false)])
        #expect(test.transport(0).writes.isEmpty)
    }

    @Test func messageNotSent_showsItsResult() async throws {
        let test = try MessagingScenario([ScriptedTransport(receipt: .rejected)])
        let chat = test.openChat()
        await test.open()

        chat.send("hi")
        await test.wait { chat.bubbles.last?.state == .notSent(canTryAgain: false) }

        #expect(try test.stored().map(\.status) == [.rejected])
    }

    @Test func received_isStoredAsNotMine() async throws {
        await test.open()

        try await test.deliver("hello", at: 50)

        let stored = try #require(try test.stored().first)
        #expect(stored.body == "hello")
        #expect(!stored.isMine)
        #expect(stored.status == .sent)
    }

    @Test("spec:message-history/late-arrival-slots-into-place")
    func lateArrival_isShownAtItsTime() async throws {
        await test.open()
        let chat = test.openChat()

        try await test.deliver("B", at: 200)
        try await test.deliver("A", at: 100)

        #expect(chat.bubbles.map(\.text) == ["A", "B"])
    }

    @Test func secondCopyOfAStoredMessage_isShownOnce() async throws {
        try test.save("hello", at: 10)
        await test.open()
        let chat = test.openChat()

        try await test.deliver("hello", at: 10)

        #expect(chat.bubbles.count == 1)
    }

    /// Reading the history again adds the missed messages in their place, before a live one already shown.
    @Test func historyReadAgain_addsMissedMessages_inTheirPlace() async throws {
        try test.save("old", at: 10)
        await test.open()
        let chat = test.openChat()
        try await test.deliver("live", at: 30)
        try test.save("missed", at: 20)

        await test.fetch()

        #expect(chat.bubbles.map(\.id) == ["old", "missed", "live"])
    }

    /// The server is untrusted, and under its id the message could not be found again.
    @Test func wrongConversationId_isNotUsed() async throws {
        await test.open()

        await test.deliver(try .readable("hi", id: "r2", conversationId: "wrong-conversation-id"))

        #expect(try test.stored().map(\.body) == ["hi"])
    }

    /// An empty chat would look like one without a history.
    @Test func historyThatCannotBeRead_showsTheError_andKeepsWhatIsShown() async throws {
        await test.open()
        let chat = test.makeChat(repository: UnreadableThreads())
        chat.open()
        try await test.deliver("already on screen")
        #expect(chat.bubbles.count == 1)

        chat.loadHistory()

        #expect(chat.error == "Couldn't load this conversation from this device. Reopen it to retry.")
        #expect(chat.bubbles.map(\.text) == ["already on screen"])
    }
}

private struct UnreadableThreads: MessageRepository {
    struct Failure: Error {}

    func save(_ message: StoredMessage) throws {}
    func contains(messageId: String) throws -> Bool { false }
    func loadThread(conversationId: String) throws -> [StoredMessage] { throw Failure() }
    func latestPerConversation() throws -> [StoredMessage] { [] }
}
