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

    /// Slightly longer than the server's backlog settle window (`cloak.messages.backlog-settle-lag`).
    static let settleDelay: Duration = .seconds(4)

    /// One entry per conversation, newest-message-first (order comes from `latestPerConversation()`).
    private(set) var conversations: [ConversationSummary] = []
    private(set) var error: String?
    /// Something to know that is not an error. Once set, it stays for as long as this view model lives.
    private(set) var notice: String?
    /// Goes up when a sync ends, so an open chat can show what it fetched.
    private(set) var syncCount = 0

    private let repository: any MessageRepository
    private let backlogSync: any BacklogSyncing
    private let unopened: any UnopenedMessageStore
    private let settleDelay: Duration
    /// The running sync. Not tied to a view, so leaving the list or letting go of a pull does not cut it short.
    @ObservationIgnored private var sync: Task<Void, Never>?

    init(repository: any MessageRepository, backlogSync: any BacklogSyncing,
         unopened: any UnopenedMessageStore,
         settleDelay: Duration = ConversationListViewModel.settleDelay) {
        self.repository = repository
        self.backlogSync = backlogSync
        self.unopened = unopened
        self.settleDelay = settleDelay
    }

    /// Reads the current list from local history. Call from the view's `.task`.
    func load() {
        do {
            conversations = try repository.latestPerConversation().map {
                ConversationSummary(
                    conversationId: $0.conversationId,
                    peerSub: $0.peerSub,
                    lastMessage: $0.body,
                    sentAt: $0.sentAt)
            }
            error = nil
        } catch {
            Self.log.error("Conversation list read failed \(Log.kind(of: error), privacy: .public)")
            self.error = Self.readFailureMessage
        }
    }

    /// Pulls any messages missed while away, then reloads from local history — the backlog sync is
    /// what keeps local history caught up after the app was closed; local history stays the single
    /// source of truth for what the list renders.
    ///
    /// A sync that could not complete surfaces on `self.error`. A stuck backlog is otherwise
    /// invisible: the list still renders (from local history) and simply stops growing, so without
    /// this the user is shown a silently-truncated inbox (root CLAUDE.md — never silently drop).
    /// A repository read failure from `load()` takes precedence: it makes the whole list untrustworthy.
    ///
    /// Joins a sync that is already running rather than starting a second one.
    func refresh() async {
        let running = sync ?? Task {
            await syncAndLoad()
            sync = nil
        }
        sync = running
        await running.value
    }

    private func syncAndLoad() async {
        let result = await backlogSync.sync()
        if result.explainsEarlierMessages { notice = Self.earlierMessagesNotice }
        load()
        if error == nil { error = Self.message(for: result.outcome) ?? tellOfUnopened() }
        syncCount += 1
    }

    /// The list's on-appear pull. The server withholds a message until it settles, so one sent just
    /// before the list appeared is collected by a single follow-up pull rather than waiting for the
    /// next launch. Live delivery only reaches devices that are connected when a message is routed.
    func refreshOnAppear() async {
        await refresh()
        try? await Task.sleep(for: settleDelay)
        guard !Task.isCancelled else { return }
        await refresh()
    }

    /// Catches up after an ended sign-in. A sync still running can be one the ended sign-in is about to fail, so this
    /// one starts after it.
    func signedInAgain() async {
        await sync?.value
        await refreshOnAppear()
    }

    /// User-facing text for a sync outcome. Deliberately generic — a peer's `sub`, a message id, or
    /// an underlying error's description must never reach the screen
    /// (app/CLAUDE.md Project notes, keel-ios:observability).
    private static func message(for outcome: BacklogSyncOutcome) -> String? {
        switch outcome {
        case .completed: nil
        case .unreachable: "Couldn't check for new messages. Pull down or reopen to retry."
        case .blocked: "Couldn't save new messages on this device. Reopen to retry."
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
        return messageIds.count == 1
            ? "1 message couldn't be opened on this device and was skipped."
            : "\(messageIds.count) messages couldn't be opened on this device and were skipped."
    }
}
