import Foundation
import OSLog

/// A single message bubble rendered in the chat thread.
struct ChatBubble: Identifiable, Equatable, Sendable {
    let id: String
    let text: String
    let isMine: Bool
    let sentAt: Date
    /// How far one of the user's messages is; `nil` for a received one.
    private(set) var state: OutgoingState?

    init(id: String, text: String, isMine: Bool, sentAt: Date, state: OutgoingState?) {
        self.id = id
        self.text = text
        self.isMine = isMine
        self.sentAt = sentAt
        show(state)
    }

    /// Every state, stored or just told, comes through here: a message that is too long would only be refused again,
    /// so it is never offered for another try.
    mutating func show(_ state: OutgoingState?) {
        let isHopeless = state == .notSent(canTryAgain: true) && MessageContent(sentAt: sentAt, text: text).isTooLong
        self.state = isHopeless ? .notSent(canTryAgain: false) : state
    }
}

private extension ChatBubble {
    init(_ message: StoredMessage) {
        self.init(
            id: message.messageId, text: message.body, isMine: message.isMine, sentAt: message.sentAt,
            // One that the store has as being sent has not been accepted, so it must not look sent.
            state: message.isMine ? OutgoingState(result: message.status) ?? .waiting : nil)
    }
}

/// Drives the chat thread screen: compose and receive messages, backed by the local encrypted history
/// (`MessageRepository`) as the authoritative source of truth. Connecting, sending, decrypting and saving are the
/// ``Messaging``'s, which goes on after this screen has gone; this follows its events.
///
/// keel-ios:screens-and-design-system: `@Observable` VM — all behaviour here; the view is a dumb pass-through.
/// keel-ios:concurrency: `@MainActor` for Swift 6 strict concurrency.
/// keel-ios:api-and-errors: Every error path surfaces on `self.error`; nothing is silently dropped.
@MainActor @Observable final class ChatThreadViewModel {
    private static let log = Log.logger(category: "conversation")
    /// Shown for one inbound message that cannot be opened; the error's own text never reaches the screen.
    private static let unreadableMessage = "A message couldn't be opened on this device and was skipped."
    private static let sendFailedMessage = "Your message couldn't be sent."
    private static let historyFailedMessage =
        "Couldn't load this conversation from this device. Reopen it to retry."

    /// Ordered (by `sentAt`) list of message bubbles in this thread.
    private(set) var bubbles: [ChatBubble] = []
    /// The contact's key changes, oldest first; the chat shows a notice for each.
    private(set) var keyChanges: [KeyChange] = []
    /// Non-nil when the history cannot be read or a new message cannot be saved.
    private(set) var error: String?
    /// How many of the contact's messages couldn't be opened, of those that showed here first.
    var unopenedNotice: String? { unopened.text(one: Self.unreadableMessage) }

    var showsConnecting: Bool { messaging.showsConnecting }
    /// Whether any line shows under the messages. Each of them must be named here, or it would not show alone.
    var hasLines: Bool { unopenedNotice != nil || error != nil || showsConnecting }

    /// Whether nothing covers this chat: the lock, the sign-in screen or, as the user goes back, the list.
    /// Asked again before telling the user anything, because a screen hears of a change only with its next frame.
    let isAppInFront: @MainActor () -> Bool
    private let unopened: UnopenedTelling

    private let recipient: ResolvedRecipient
    private let repository: MessageRepository
    private let keyChangeLog: any KeyChangeReading
    private let messaging: Messaging

    /// Canonical id shared with the server (`ConversationKey.of`), computed once from the two
    /// participant subs — cheap and immutable for the lifetime of this thread.
    private let conversationId: String

    init(
        recipient: ResolvedRecipient,
        repository: MessageRepository,
        mySub: String,
        keyChangeLog: any KeyChangeReading,
        messaging: Messaging,
        unopened: any UnopenedMessageStore,
        clock: any Clock<Duration>,
        isAppInFront: @escaping @MainActor () -> Bool
    ) {
        self.recipient = recipient
        self.repository = repository
        self.keyChangeLog = keyChangeLog
        self.messaging = messaging
        self.unopened = UnopenedTelling(
            from: recipient.sub, store: unopened, messaging: messaging, clock: clock, canBeSeen: isAppInFront)
        self.isAppInFront = isAppInFront
        self.conversationId = ConversationKey.of([mySub, recipient.sub])
    }

    /// Shows the stored history and follows what happens from then on. Call when the chat appears, not in `init`:
    /// SwiftUI also makes view models that it never shows.
    func open() {
        // Before the history is read, with no suspension in between, so no message is missed.
        messaging.events.observe(self) { [weak self] in self?.follow($0) }
        loadHistory()
    }

    /// The chat has come to the front, where the user can see it, or has left it.
    func screenChanged(isInFront: Bool) { unopened.screenChanged(isInFront: isInFront) }

    /// The end of the count has come into sight or has left it.
    func unopenedNoticeChanged(isVisible: Bool) { unopened.noticeChanged(isVisible: isVisible) }

    /// The count, if this chat is to have VoiceOver say it.
    func takeUnopenedAnnouncement() -> String? { unopened.takeAnnouncement() ? unopenedNotice : nil }

    /// Whether this chat is to have VoiceOver say "Connecting…".
    func takeConnectingAnnouncement() -> Bool { messaging.takeConnectingAnnouncement() }

    private func follow(_ event: MessageEvent) {
        switch event {
        case .received(let message) where message.peerSub == recipient.sub:
            loadKeyChanges()
            insert(ChatBubble(message))
        case .outgoing(let messageId, recipient.sub, let state):
            guard let index = bubbles.firstIndex(where: { $0.id == messageId }) else { return }
            bubbles[index].show(state)
        case .unopened(recipient.sub):
            unopened.look()
        case .keysChanged(recipient.sub):
            loadKeyChanges()
        case .synced:
            loadHistory()
            unopened.look()
        case .received, .outgoing, .unopened, .keysChanged:
            break  // Another contact's.
        }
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
            let stored = try repository.loadThread(conversationId: conversationId).map(bubble(for:))
            if bubbles.isEmpty {
                bubbles = stored
            } else {
                let shown = Set(bubbles.map(\.id))
                stored.filter { !shown.contains($0.id) }.forEach(insert)
            }
            clearError(Self.historyFailedMessage)
        } catch {
            Self.log.error("History read failed \(Log.kind(of: error), privacy: .public)")
            self.error = Self.historyFailedMessage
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

    /// Saves `text` in the outgoing queue and shows it. The queue sends it, however long that takes.
    /// - Returns: whether it was saved. Otherwise there is no message, and the text should stay where it was written.
    @discardableResult
    func send(_ text: String) -> Bool {
        do {
            // Shown before the queue goes on, so that every state it tells finds the bubble.
            try messaging.queue.add(text, to: recipient) { insert(ChatBubble($0)) }
        } catch {
            Self.log.error("Send not saved \(Log.kind(of: error), privacy: .public)")
            self.error = Self.sendFailedMessage
            return false
        }
        clearError(Self.sendFailedMessage)
        return true
    }

    /// Sends a message that is not sent once more. It moves to the end, as written now.
    func tryAgain(_ messageId: String) {
        // A second tap finds it on its way already.
        guard bubbles.contains(where: { $0.id == messageId && $0.state == .notSent(canTryAgain: true) }) else { return }
        do {
            try messaging.queue.tryAgain(messageId)
        } catch {
            Self.log.error("Try again not saved \(Log.kind(of: error), privacy: .public)")
            self.error = Self.sendFailedMessage
            return
        }
        clearError(Self.sendFailedMessage)
        showAtItsNewTime(messageId)
    }

    /// Another error stays until its own cause is over.
    private func clearError(_ message: String) {
        if error == message { error = nil }
    }

    /// Only the store knows the message's new time. When it cannot be read, the message is queued all the same and
    /// takes its place when the chat is opened again. Meanwhile it shows what the queue knows of it, and waits if the
    /// queue could not read it either.
    private func showAtItsNewTime(_ messageId: String) {
        do {
            let stored = try repository.loadThread(conversationId: conversationId)
            guard let message = stored.first(where: { $0.messageId == messageId }) else { return }
            bubbles.removeAll { $0.id == messageId }
            insert(bubble(for: message))
        } catch {
            Self.log.error("History read failed \(Log.kind(of: error), privacy: .public)")
            guard let index = bubbles.firstIndex(where: { $0.id == messageId }) else { return }
            bubbles[index].show(messaging.queue.state(of: messageId) ?? .waiting)
        }
    }

    /// The queue knows more of a message being sent than its row does: its result may not be saved yet.
    private func bubble(for message: StoredMessage) -> ChatBubble {
        var bubble = ChatBubble(message)
        guard message.isMine, let state = messaging.queue.state(of: message.messageId) else { return bubble }
        bubble.show(state)
        return bubble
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
