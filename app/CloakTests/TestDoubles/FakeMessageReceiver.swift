import Foundation
import GRDB
import os
@testable import Cloak

/// Reads a message's content straight from its ciphertext and stores it in `repository`, for alice. Fails when the
/// repository does.
final class FakeMessageReceiver: MessageReceiving {
    private let repository: any MessageRepository
    private let count = OSAllocatedUnfairLock(initialState: 0)

    init(_ repository: any MessageRepository) { self.repository = repository }

    /// How many messages were handed over.
    var received: Int { count.withLock { $0 } }

    func receive(_ message: ReceivedMessage) throws -> ReceiveOutcome {
        count.withLock { $0 += 1 }
        if try repository.contains(messageId: message.messageId) { return .alreadyStored }
        guard let content = Self.content(of: message) else { return .unopenable }
        let stored = StoredMessage(
            messageId: message.messageId, conversationId: ConversationKey.of(["alice", message.senderSub]),
            peerSub: message.senderSub, isMine: false, sentAt: content.sentAt, body: content.text, status: .sent)
        try repository.save(stored)
        return .saved(stored)
    }

    private static func content(of message: ReceivedMessage) -> MessageContent? {
        Data(base64Encoded: message.ciphertext).flatMap { try? MessageContent.deserialize($0) }
    }
}

/// Unopened messages in memory, all from bob.
final class FakeUnopenedMessages: UnopenedMessageStore {
    private let ids: OSAllocatedUnfairLock<[String]>

    init(_ ids: String...) { self.ids = OSAllocatedUnfairLock(initialState: ids) }

    func untold(from peerSub: String?) throws -> [UnopenedMessage] {
        ids.withLock { $0 }.map { UnopenedMessage(messageId: $0, peerSub: "bob") }
    }
    func markTold(_ messageIds: [String]) throws { ids.withLock { $0.removeAll { messageIds.contains($0) } } }
    func deleteNoticed(before date: Date) throws {}
}

extension ConversationListViewModel {
    /// A list with no unopened messages to tell of.
    convenience init(repository: any MessageRepository, backlogSync: any BacklogSyncing,
                     settleDelay: Duration = ConversationListViewModel.settleDelay) {
        self.init(repository: repository, backlogSync: backlogSync, unopened: FakeUnopenedMessages(),
                  settleDelay: settleDelay)
    }
}

extension MessageCrypting {
    /// The fakes only encrypt: received messages go to a ``MessageReceiving``.
    func open<T>(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32,
                 saving: (Data, Database) throws -> T) throws -> T {
        throw OpensNothing()
    }
}

private struct OpensNothing: Error {}

extension MessageCrypto {
    /// Opens a message without saving it.
    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32) throws -> Data {
        try open(ciphertext, type: type, from: senderSub, deviceId: deviceId) { plaintext, _ in plaintext }
    }
}
