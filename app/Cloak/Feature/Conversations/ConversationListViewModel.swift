import Foundation
import OSLog

/// A conversation's preview row for the conversation list: the newest message in that conversation,
/// as recorded in local encrypted history (not a live network fetch).
struct ConversationSummary: Identifiable, Equatable, Sendable {
    let conversationId: String
    let peerSub: String
    let lastMessage: String
    let sentAt: Date

    var id: String { conversationId }
}

/// Drives the conversation list screen from local encrypted history: the spec's decrypt-once
/// invariant makes local history — not the server — authoritative for what the list shows, so the
/// list renders on relaunch with no network at all (app/CLAUDE.md encryption boundary).
///
/// keel-ios:screens-and-design-system: `@Observable` VM — all behaviour here; the view is a dumb pass-through.
/// keel-ios:concurrency: `@MainActor` for Swift 6 strict concurrency.
/// keel-ios:api-and-errors: A repository read failure surfaces on `self.error`; it must never be presented as an
/// empty inbox, since that would misrepresent a read failure as "no conversations yet."
@MainActor @Observable final class ConversationListViewModel {
    private static let log = Log.logger(category: "conversation")
    /// Shown when local history cannot be read; the store error's own text (its SQL) never reaches the screen.
    static let readFailureMessage = "Couldn't load your conversations from this device. Reopen Cloak to retry."

    /// Shown after a reinstall or a sign-out, when the server holds messages made for this person's earlier keys.
    private static let earlierMessagesNotice =
        "Messages from before you signed in on this iPhone can't be shown here."

    /// The scheduler repeats the fetch until saving works.
    private static let saveFailedMessage = "Couldn't save new messages on this iPhone. Cloak will keep trying."

    /// One entry per conversation, newest-message-first (order comes from `latestPerConversation()`).
    private(set) var conversations: [ConversationSummary] = []
    /// A repository read failure takes precedence: it makes the whole list untrustworthy.
    var error: String? { readError ?? syncError }
    /// Something to know that is not an error. Once set, it stays for as long as this view model lives.
    private(set) var notice: String?
    private var readError: String?
    /// What the last sync to reach the server found wrong.
    private var syncError: String?

    private let repository: any MessageRepository
    private let messaging: Messaging
    private let unopened: any UnopenedMessageStore

    init(repository: any MessageRepository, messaging: Messaging, unopened: any UnopenedMessageStore) {
        self.repository = repository
        self.messaging = messaging
        self.unopened = unopened
    }

    /// Shows the list and follows what happens from then on. Call when the list appears, not in `init`: SwiftUI also
    /// makes view models that it never shows.
    func open() {
        messaging.events.observe(self) { [weak self] in self?.follow($0) }
        load()
    }

    /// Reads the current list from local history.
    func load() {
        do {
            conversations = try repository.latestPerConversation().map {
                ConversationSummary(
                    conversationId: $0.conversationId,
                    peerSub: $0.peerSub,
                    lastMessage: $0.body,
                    sentAt: $0.sentAt)
            }
            readError = nil
        } catch {
            Self.log.error("Conversation list read failed \(Log.kind(of: error), privacy: .public)")
            readError = Self.readFailureMessage
        }
    }

    /// The user pulled the list down.
    func refresh() async { await messaging.refresh() }

    private func follow(_ event: MessageEvent) {
        switch event {
        case .received, .outgoing: load()
        case .synced(let result): take(result)
        case .unopened, .keysChanged: break
        }
    }

    /// A stuck backlog is otherwise invisible: the list still renders (from local history) and simply stops growing, so
    /// without a word the user is shown a silently-truncated inbox (root CLAUDE.md — never silently drop). The texts
    /// are deliberately generic — a peer's `sub`, a message id, or an underlying error's description must never reach
    /// the screen (app/CLAUDE.md Project notes, keel-ios:observability).
    private func take(_ result: BacklogSyncResult) {
        if result.explainsEarlierMessages { notice = Self.earlierMessagesNotice }
        load()
        switch result.outcome {
        case .completed:
            // Behind a read failure the user would not see it, so they are told after a later sync.
            syncError = readError == nil ? tellOfUnopened() : nil
        case .blocked:
            syncError = Self.saveFailedMessage
        case .unreachable:
            break  // Being offline is no error, and says nothing about saving.
        }
    }

    /// The text for the messages that couldn't be opened and that the user was not told of, live ones included, which
    /// from then on count as told.
    private func tellOfUnopened() -> String? {
        let messageIds: [String]
        do {
            messageIds = try unopened.untold(from: nil).map(\.messageId)
        } catch {
            Self.log.error("Unopened messages read failed \(Log.kind(of: error), privacy: .public)")
            return nil
        }
        guard !messageIds.isEmpty else { return nil }
        do {
            try unopened.markTold(messageIds)
        } catch {
            // Shown all the same, and told again after the next sync.
            Self.log.error("Unopened messages not marked told \(Log.kind(of: error), privacy: .public)")
        }
        messaging.confirmationsAdded()
        return messageIds.count == 1
            ? "1 message couldn't be opened on this device and was skipped."
            : "\(messageIds.count) messages couldn't be opened on this device and were skipped."
    }
}
