import Foundation

/// `sending`: in the outgoing queue. `rejected`: refused for good, so it is never offered to be sent again.
enum MessageStatus: String, Codable, Sendable { case sending, sent, failed, rejected }

/// A message in the local encrypted history (plaintext `body`, protected at rest by SQLCipher).
struct StoredMessage: Equatable, Sendable {
    let messageId: String
    let conversationId: String
    let peerSub: String
    let isMine: Bool
    let sentAt: Date
    let body: String
    var status: MessageStatus
}

protocol MessageRepository: Sendable {
    func save(_ message: StoredMessage) throws
    /// Whether this message is already in local history.
    func contains(messageId: String) throws -> Bool
    func updateStatus(messageId: String, status: MessageStatus) throws
    func loadThread(conversationId: String) throws -> [StoredMessage]
    func latestPerConversation() throws -> [StoredMessage]
}
