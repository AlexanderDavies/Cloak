import Foundation
import OSLog

/// A single message bubble rendered in the chat thread.
struct ChatBubble: Identifiable, Equatable, Sendable {
    let id: String
    let text: String
    let isMine: Bool
    let sentAt: Date
    var status: MessageStatus
}

private extension ChatBubble {
    init(_ message: StoredMessage) {
        self.init(
            id: message.messageId, text: message.body, isMine: message.isMine, sentAt: message.sentAt,
            status: message.status)
    }
}

/// Drives the chat thread screen: compose and receive messages, backed by the local encrypted history
/// (`MessageRepository`) as the authoritative source of truth. Connecting, encrypting and sending are the
/// ``ChatConnection``'s, which can outlive this screen; decrypting and saving are the ``MessageReceiving``'s.
///
/// keel-ios:screens-and-design-system: `@Observable` VM — all behaviour here; the view is a dumb pass-through.
/// keel-ios:concurrency: `@MainActor` for Swift 6 strict concurrency.
/// keel-ios:api-and-errors: Every error path surfaces on `self.error`; nothing is silently dropped.
@MainActor @Observable final class ChatThreadViewModel {
    private static let log = Log.logger(category: "conversation")
    /// Shown for an inbound message that cannot be opened; the error's own text never reaches the screen.
    private static let unreadableMessage = "A message couldn't be opened on this device and was skipped."

    /// Shown when this iPhone's store failed on an inbound message; the next backlog sync fetches it again.
    private static let saveFailedMessage = "Couldn't save new messages on this device. Reopen to retry."

    private static let connectFailedMessage = "Couldn't connect for new messages. Reopen the conversation to retry."
    private static let sendFailedMessage = "Your message couldn't be sent."

    /// Ordered (by `sentAt`) list of message bubbles in this thread.
    private(set) var bubbles: [ChatBubble] = []
    /// The contact's key changes, oldest first; the chat shows a notice for each.
    private(set) var keyChanges: [KeyChange] = []
    /// Non-nil when connecting, sending, or opening a message fails.
    private(set) var error: String?
    /// The message that ``error`` is about, while it says that one couldn't be sent.
    @ObservationIgnored private var failedMessageId: String?
    /// Goes up when the ended connection is wanted again; the view then runs ``start()`` again.
    private(set) var restartCount = 0

    private let recipient: ResolvedRecipient
    private let repository: MessageRepository
    private let receiver: any MessageReceiving
    private let keyChangeLog: any KeyChangeReading
    private let connections: ChatConnections
    /// The connection this chat last opened. Taken when the chat opens, not in `init`: SwiftUI also makes view models
    /// that it never shows.
    @ObservationIgnored private var connection: ChatConnection?

    /// Canonical id shared with the server (`ConversationKey.of`), computed once from the two
    /// participant subs — cheap and immutable for the lifetime of this thread.
    private let conversationId: String

    init(
        recipient: ResolvedRecipient,
        repository: MessageRepository,
        mySub: String,
        receiver: any MessageReceiving,
        keyChangeLog: any KeyChangeReading,
        connections: ChatConnections
    ) {
        self.recipient = recipient
        self.repository = repository
        self.receiver = receiver
        self.keyChangeLog = keyChangeLog
        self.connections = connections
        self.conversationId = ConversationKey.of([mySub, recipient.sub])
    }

    /// Restores this thread, with its key changes, from local encrypted history. Called again, it adds what has been
    /// stored since and keeps what is on screen.
    ///
    /// A read failure surfaces on `self.error` and leaves `bubbles` untouched — local history is
    /// authoritative (decrypt-once means the server cannot re-serve it), so a failed read must never
    /// be presented as "this conversation is empty," and must never clobber a bubble already on
    /// screen from a live message that arrived first.
    func loadHistory() {
        loadKeyChanges()
        do {
            let stored = try repository.loadThread(conversationId: conversationId).map { ChatBubble($0) }
            if bubbles.isEmpty {
                bubbles = stored
            } else {
                let shown = Set(bubbles.map(\.id))
                stored.filter { !shown.contains($0.id) }.forEach(insert)
            }
        } catch {
            Self.log.error("History read failed \(Log.kind(of: error), privacy: .public)")
            self.error = "Couldn't load this conversation from this device. Reopen it to retry."
        }
    }

    /// Read again wherever this chat's contact can have got a new key: on opening, after a backlog sync, after a
    /// message was saved, and when sending replaced the key. A failed read keeps the notices already shown; it is only
    /// logged, because the messages are unaffected.
    private func loadKeyChanges() {
        do {
            keyChanges = try keyChangeLog.changes(peerSub: recipient.sub)
        } catch {
            Self.log.error("Key change read failed \(Log.kind(of: error), privacy: .public)")
        }
    }

    /// Shows the stored history, then stays connected until the connection fails or the view's task is cancelled.
    /// Called from the view's `.task` modifier, again for each new ``restartCount``.
    ///
    /// Neither error is dropped here: `CancellationError` means that the user left, and any other is already on
    /// `self.error`, set by the connection's `onFailure` before the messages that failed with it.
    func start() async {
        // Listens before it reads the history, with no suspension in between, so no message's result is missed.
        let connection = openConnection()
        loadHistory()
        do {
            try await connection.run()
        } catch is CancellationError {
            // View dismissed — not an error to surface.
        } catch {
            // Already shown by `onFailure`.
        }
    }

    /// Gets the contact's connection, which can be one still finishing, and has it report to this chat.
    private func openConnection() -> ChatConnection {
        let connection = connections.connection(for: recipient)
        connection.onStatus = { [weak self] messageId, status in self?.show(status, for: messageId) }
        connection.onMessage = { [weak self] envelope in await self?.receive(envelope) }
        connection.onKeysReplaced = { [weak self] in self?.loadKeyChanges() }
        connection.onFailure = { [weak self] in self?.error = Self.connectFailedMessage }
        self.connection = connection
        return connection
    }

    /// Stores and shows `text` as `sending`, then hands it to the connection, which reports the outcome.
    ///
    /// The row is persisted **before** the connection does anything: setting up a session fetches the recipient's
    /// pre-key bundle over the network, so it fails in the ordinary offline/server-down case, and that still has to
    /// leave a `failed` row, never silently lose the message (root CLAUDE.md §key-principles).
    func send(_ text: String) async {
        let messageId = UUID().uuidString.lowercased()  // the one form the server returns
        let content = MessageContent(sentAt: Date(), text: text)
        do {
            try repository.save(StoredMessage(
                messageId: messageId, conversationId: conversationId, peerSub: recipient.sub,
                isMine: true, sentAt: content.sentAt, body: text, status: .sending))
        } catch {
            Self.log.error(
                "Send not saved messageId=\(messageId, privacy: .public) \(Log.kind(of: error), privacy: .public)")
            showSendError(for: messageId)  // even if the connection has ended: no bubble shows this failure
            return
        }
        insert(ChatBubble(id: messageId, text: text, isMine: true, sentAt: content.sentAt, status: .sending))
        await (connection ?? openConnection()).send(content, messageId: messageId)
    }

    private func show(_ status: MessageStatus, for messageId: String) {
        if let index = bubbles.firstIndex(where: { $0.id == messageId }) { bubbles[index].status = status }
        switch status {
        // Every later message fails too, until the chat is reopened: that advice matters more than this one message,
        // whose bubble says that it failed.
        case .failed where connection?.hasEnded == true: error = Self.connectFailedMessage
        case .failed: showSendError(for: messageId)
        // Accepted after it was shown as failed.
        case .sent where error == Self.sendFailedMessage && failedMessageId == messageId: error = nil
        // A rejected message's bubble says that it failed, and there is nothing to try again.
        case .sent, .sending, .rejected: break
        }
    }

    private func showSendError(for messageId: String) {
        error = Self.sendFailedMessage
        failedMessageId = messageId
    }

    /// Has an inbound message decrypted and saved, and shows it at its sentAt-sorted position. A message that cannot be
    /// opened or saved surfaces on `self.error` and does not stop the inbound stream.
    ///
    /// The delivery frame's server-stamped `fromSub` identifies the real sender. All of a user's
    /// inbound traffic arrives on one stream, so frames from anyone other than this thread's peer
    /// are ignored here; the backlog sync collects them.
    func receive(_ env: MessageEnvelope) async {
        // `fromSub` is nil only on frames that predate the delivery contract; fall back to the peer.
        let senderSub = env.fromSub ?? recipient.sub
        guard senderSub == recipient.sub else { return }
        do {
            switch try receiver.receive(ReceivedMessage(env, from: senderSub)) {
            case .saved(let message):
                loadKeyChanges()
                insert(ChatBubble(message))
            case .alreadyStored:
                break  // On screen, or a backlog sync just saved it: the chat reads its history when that sync ends.
            case .unopenable:
                error = Self.unreadableMessage
            }
        } catch {
            self.error = Self.saveFailedMessage  // logged by the receiver
        }
    }

    /// Inserts a bubble at its sentAt-sorted position (late arrivals slot in, not appended).
    ///
    /// Guards against a duplicate id: the same message can reach this thread twice — once via the
    /// live stream and once via the backlog pull (or `loadHistory`) — and the repository's `save`
    /// dedupes at the storage layer, but the in-memory bubble list needs its own guard so the two
    /// paths can never double-render.
    private func insert(_ bubble: ChatBubble) {
        guard !bubbles.contains(where: { $0.id == bubble.id }) else { return }
        let insertIndex = bubbles.firstIndex { $0.sentAt > bubble.sentAt } ?? bubbles.endIndex
        bubbles.insert(bubble, at: insertIndex)
    }
}

// MARK: - Signing in again

extension ChatThreadViewModel {
    /// Catches up after an ended sign-in: connects again unless a connection is open, and clears the errors of the old
    /// one. Failed messages stay failed, for the user to send again.
    func signedInAgain() {
        if error == Self.connectFailedMessage || error == Self.sendFailedMessage { error = nil }
        guard let connection, !connection.hasEnded else {
            restartCount += 1
            return
        }
        connection.signedInAgain()
    }
}
