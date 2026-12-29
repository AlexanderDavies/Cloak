import Foundation
import OSLog

/// A conversation's preview row for the conversation list: the newest message in that conversation,
/// as recorded in local encrypted history (not a live network fetch).
struct ConversationSummary: Identifiable, Equatable, Sendable {
    let conversationId: String
    let peerSub: String
    let lastMessage: String
    let sentAt: Date
    /// It is one of the user's and was given up. One still waiting or being sent is not.
    let isNotSent: Bool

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
    static let savingFailure: LocalizedStringResource =
        "Couldn't save new messages on this iPhone. Cloak will keep trying."
    static let expiryNotice: LocalizedStringResource =
        "Some messages sent to you weren't delivered within 30 days and were deleted."

    /// How long a message that couldn't be opened is remembered.
    private static let unopenedRetention: TimeInterval = 30 * 24 * 60 * 60

    /// One entry per conversation, newest-message-first (order comes from `latestPerConversation()`).
    private(set) var conversations: [ConversationSummary] = []
    /// A repository read failure: it makes the whole list untrustworthy.
    private(set) var error: String?
    /// Something to know that is not an error. Once set, it stays for as long as this view model lives.
    private(set) var notice: String?
    /// How many messages couldn't be opened, of those the user was first told of here since coming to the list.
    var unopenedNotice: String? {
        unopened.text(one: "1 message couldn't be opened on this device and was skipped.")
    }
    /// Messages for the user expired on the server. Stays, like the count above, until the user leaves the list.
    private(set) var showsExpiryNotice = false
    /// A stuck backlog is otherwise invisible: the list still renders (from local history) and simply stops growing, so
    /// without a word the user is shown a silently-truncated inbox (root CLAUDE.md — never silently drop).
    var showsSavingFailure: Bool { messaging.isSavingBlocked }
    var showsConnecting: Bool { messaging.showsConnecting }

    /// Whether neither the lock nor the sign-in screen covers the app's screens. Asked again before telling the user
    /// anything, because a screen hears of a change only with its next frame.
    let isAppInFront: @MainActor () -> Bool
    private var isInFront = false
    private var unopened: UnopenedTelling
    private var hasDeletedOldRecords = false

    private let repository: any MessageRepository
    private let messaging: Messaging
    private let unopenedStore: any UnopenedMessageStore
    private let expiry: any ExpiryStore
    private let now: () -> Date

    init(repository: any MessageRepository, messaging: Messaging, unopened: any UnopenedMessageStore,
         expiry: any ExpiryStore, isAppInFront: @escaping @MainActor () -> Bool, now: @escaping () -> Date) {
        self.repository = repository
        self.messaging = messaging
        unopenedStore = unopened
        self.unopened = UnopenedTelling(from: nil, store: unopened, messaging: messaging)
        self.expiry = expiry
        self.isAppInFront = isAppInFront
        self.now = now
    }

    /// Shows the list and follows what happens from then on. Call when the list appears, not in `init`: SwiftUI also
    /// makes view models that it never shows.
    func open() {
        messaging.events.observe(self) { [weak self] in self?.follow($0) }
        load()
        deleteOldRecords()
    }

    /// Once for each launch: one list lives as long as the user is signed in.
    private func deleteOldRecords() {
        guard !hasDeletedOldRecords else { return }
        hasDeletedOldRecords = true
        do {
            try unopenedStore.deleteNoticed(before: now().addingTimeInterval(-Self.unopenedRetention))
        } catch {
            Self.log.error("Old unopened records not deleted \(Log.kind(of: error), privacy: .public)")
        }
    }

    /// The list has come to the front, where the user can see it, or has left it.
    func screenChanged(isInFront: Bool) {
        self.isInFront = isInFront
        tell()
    }

    /// The user has gone to another screen, so what the list told them goes. Being covered by the lock is not leaving.
    func screenLeft() {
        unopened.startAfresh()
        showsExpiryNotice = false
    }

    /// Reads the current list from local history.
    func load() {
        do {
            conversations = try repository.latestPerConversation().map {
                ConversationSummary(
                    conversationId: $0.conversationId,
                    peerSub: $0.peerSub,
                    lastMessage: $0.body,
                    sentAt: $0.sentAt,
                    isNotSent: isNotSent($0))
            }
            error = nil
        } catch {
            Self.log.error("Conversation list read failed \(Log.kind(of: error), privacy: .public)")
            self.error = Self.readFailureMessage
        }
    }

    /// The queue knows more of a message being sent than its row does: its result may not be saved yet.
    private func isNotSent(_ message: StoredMessage) -> Bool {
        guard message.isMine else { return false }
        let state = messaging.queue.state(of: message.messageId) ?? OutgoingState(result: message.status)
        return state?.isNotSent ?? false
    }

    /// The user pulled the list down.
    func refresh() async { await messaging.refresh() }

    /// Whether the list is to have VoiceOver say "Connecting…".
    func takeConnectingAnnouncement() -> Bool { messaging.takeConnectingAnnouncement() }

    private func follow(_ event: MessageEvent) {
        switch event {
        case .received, .outgoing: load()
        case .synced(let result):
            if result.explainsEarlierMessages { notice = Self.earlierMessagesNotice }
            load()
            tell()
        case .unopened: tell()
        case .keysChanged: break
        }
    }

    /// Shows what the user has not been told yet, which from then on counts as told, so only while they can see it. The
    /// texts are deliberately generic: a peer's `sub`, a message id or an underlying error's description must never
    /// reach the screen (app/CLAUDE.md Project notes, keel-ios:observability).
    private func tell() {
        guard isInFront, isAppInFront() else { return }
        unopened.tell()
        tellOfExpiry()
    }

    private func tellOfExpiry() {
        do {
            guard let expiredAt = try expiry.untold() else { return }
            showsExpiryNotice = true
            // If this fails, the notice shows all the same and is marked the next time.
            try expiry.markTold(expiredAt)
        } catch {
            Self.log.error("Telling of the expiry failed \(Log.kind(of: error), privacy: .public)")
        }
    }
}
