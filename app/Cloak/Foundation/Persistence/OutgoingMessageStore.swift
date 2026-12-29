import Foundation

/// A message of this user's that waits to be sent.
struct QueuedMessage: Equatable, Sendable {
    let messageId: String
    let peerSub: String
    let text: String
    let sentAt: Date
    /// When it last joined the queue.
    let queuedAt: Date
    /// How often sending it was started since it joined.
    let tries: Int
}

/// The queue of outgoing messages. A message is in it while its status is `sending`.
protocol OutgoingMessageStore: Sendable {
    /// Saves a new message as `sending`, last in the queue. An id already stored keeps its first copy.
    func enqueue(_ message: StoredMessage) throws
    /// In the order to send them.
    func queued() throws -> [QueuedMessage]
    /// Returns the new count.
    func recordTry(messageId: String) throws -> Int
    /// Takes a message out of the queue with its outcome, and returns whether that changed it. A message the server has
    /// is `sent` whatever was thought of it before; `failed` and `rejected` apply only to a `sending` one.
    func finish(messageId: String, as status: MessageStatus) throws -> Bool
    /// Puts a `failed` message last in the queue, as sent at `now`, and returns whether it did.
    func requeue(messageId: String, at now: Date) throws -> Bool
}
