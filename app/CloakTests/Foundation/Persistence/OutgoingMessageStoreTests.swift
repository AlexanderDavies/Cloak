import Foundation
import GRDB
import Testing
@testable import Cloak

/// The outgoing queue: what waits to be sent, in which order, and how a message leaves it.
struct OutgoingMessageStoreTests {
    private let database: DatabaseQueue
    private let repository: GRDBMessageRepository

    init() throws {
        database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
        repository = try GRDBMessageRepository(database: database)
    }

    private func message(
        _ id: String, at seconds: TimeInterval, status: MessageStatus = .sending
    ) -> StoredMessage {
        StoredMessage(messageId: id, conversationId: "c1", peerSub: "bob", isMine: true,
                      sentAt: Date(timeIntervalSince1970: seconds), body: "text of \(id)", status: status)
    }

    private func stored(_ id: String) throws -> StoredMessage {
        try #require(try repository.loadThread(conversationId: "c1").first { $0.messageId == id })
    }

    /// Puts a message in the given status, the way it gets there.
    private func enqueue(_ id: String, endingAs status: MessageStatus) throws {
        try repository.enqueue(message(id, at: 100))
        if status != .sending {
            #expect(try repository.finish(messageId: id, as: status))
        }
    }

    @Test func enqueue_newMessage_isStoredAsSendingAndQueuedAtItsSendTime() throws {
        try repository.enqueue(message("m1", at: 100, status: .sent))

        #expect(try stored("m1").status == .sending)
        #expect(try repository.queued() == [QueuedMessage(
            messageId: "m1", peerSub: "bob", text: "text of m1",
            sentAt: Date(timeIntervalSince1970: 100), queuedAt: Date(timeIntervalSince1970: 100), tries: 0)])
    }

    @Test func enqueue_idAlreadyStored_keepsTheFirstCopy() throws {
        try repository.enqueue(message("m1", at: 100))
        try repository.enqueue(message("M1", at: 200))

        #expect(try repository.queued().map(\.messageId) == ["m1"])
        #expect(try repository.loadThread(conversationId: "c1").count == 1)
    }

    @Test func requeuedOlderMessage_queued_comesLastAsANewSend() throws {
        try repository.enqueue(message("old", at: 10))
        #expect(try repository.recordTry(messageId: "old") == 1)
        #expect(try repository.finish(messageId: "old", as: .failed))
        // The phone's clock went back between these two; the queue keeps the order they were written in.
        try repository.enqueue(message("first", at: 500))
        try repository.enqueue(message("second", at: 400))
        let now = Date(timeIntervalSince1970: 300)

        #expect(try repository.requeue(messageId: "OLD", at: now))

        let queued = try repository.queued()
        #expect(queued.map(\.messageId) == ["first", "second", "old"])
        let last = try #require(queued.last)
        #expect(last.tries == 0)
        #expect(last.sentAt == now)
        #expect(last.queuedAt == now)
        #expect(try stored("old").sentAt == now)
    }

    @Test(arguments: [MessageStatus.sending, .sent, .rejected])
    func requeue_messageNotFailed_changesNothing(status: MessageStatus) throws {
        try enqueue("m1", endingAs: status)
        let queued = try repository.queued()

        #expect(try repository.requeue(messageId: "m1", at: Date(timeIntervalSince1970: 900)) == false)

        #expect(try repository.queued() == queued)
        #expect(try stored("m1").status == status)
        #expect(try stored("m1").sentAt == Date(timeIntervalSince1970: 100))
    }

    @Test func recordTry_queuedMessage_countsUp() throws {
        try repository.enqueue(message("m1", at: 100))

        #expect(try repository.recordTry(messageId: "m1") == 1)
        #expect(try repository.recordTry(messageId: "M1") == 2)
        #expect(try repository.queued().map(\.tries) == [2])
    }

    /// 0 is not a number of tries: the message is not in the queue.
    @Test(arguments: [MessageStatus.sent, .failed, .rejected])
    func recordTry_messageNotQueued_changesNothing(status: MessageStatus) throws {
        try enqueue("m1", endingAs: status)

        #expect(try repository.recordTry(messageId: "m1") == 0)
        #expect(try repository.recordTry(messageId: "unknown") == 0)

        // Accepted or not, it did not count against the message.
        let tries = try database.read { try Int.fetchOne($0, sql: "SELECT tries FROM message") }
        #expect(tries == 0)
    }

    @Test(arguments: [MessageStatus.sending, .failed, .rejected])
    func finishAsSent_messageNotYetSent_leavesTheQueue(from status: MessageStatus) throws {
        try enqueue("m1", endingAs: status)

        #expect(try repository.finish(messageId: "M1", as: .sent))

        #expect(try stored("m1").status == .sent)
        #expect(try repository.queued().isEmpty)
    }

    @Test func finishAsSent_alreadySent_changesNothing() throws {
        try enqueue("m1", endingAs: .sent)

        #expect(try repository.finish(messageId: "m1", as: .sent) == false)
    }

    @Test(arguments: [MessageStatus.failed, .rejected])
    func finishUnsuccessfully_queuedMessage_leavesTheQueue(as status: MessageStatus) throws {
        try repository.enqueue(message("m1", at: 100))

        #expect(try repository.finish(messageId: "m1", as: status))

        #expect(try stored("m1").status == status)
        #expect(try repository.queued().isEmpty)
    }

    @Test(arguments: [MessageStatus.sent, .failed, .rejected], [MessageStatus.failed, .rejected])
    func finishUnsuccessfully_messageNotSending_changesNothing(
        from status: MessageStatus, outcome: MessageStatus
    ) throws {
        try enqueue("m1", endingAs: status)

        #expect(try repository.finish(messageId: "m1", as: outcome) == false)

        #expect(try stored("m1").status == status)
    }

    /// Going back into the queue is `requeue`'s job, which also gives the message its place.
    @Test func finishAsSending_changesNothing() throws {
        try enqueue("m1", endingAs: .failed)

        #expect(try repository.finish(messageId: "m1", as: .sending) == false)

        #expect(try stored("m1").status == .failed)
    }

    @Test func savedWithoutEnqueue_isNotQueued() throws {
        try repository.save(message("m1", at: 100))

        #expect(try repository.queued().isEmpty)
    }

    @Test func interruptedSendFailed_isNoLongerQueued() throws {
        try repository.enqueue(message("m1", at: 100))

        try repository.failInterruptedSends()

        #expect(try repository.queued().isEmpty)
    }
}
