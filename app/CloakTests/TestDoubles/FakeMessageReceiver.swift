import Foundation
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
