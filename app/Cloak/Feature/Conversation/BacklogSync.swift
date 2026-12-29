import Foundation
import OSLog

/// What one backlog pull achieved, so the caller can tell the user when history is not up to date.
///
/// Deliberately carries no message id, `sub`, or error text from the failure: a sync outcome is
/// shown in the UI, and nothing that identifies a peer or a message may travel there
/// (app/CLAUDE.md Project notes, "Privacy in the UI").
enum BacklogSyncOutcome: Equatable, Sendable {
    /// Every available message was consumed (or there was nothing to consume).
    case completed
    /// A page of the backlog could not be fetched — no token, or the request failed. Transient.
    case unreachable
    /// This iPhone's store failed. The high-water mark stays before the message that met the failure, so the next sync
    /// fetches it again.
    case blocked
}

struct BacklogSyncResult: Equatable, Sendable {
    let outcome: BacklogSyncOutcome
    /// The server left out messages made for keys from before a reinstall or a sign-out, and the user is to be told
    /// now. True for one sync at most, the first on this install to reach the end of the backlog, unless that cannot be
    /// stored.
    let explainsEarlierMessages: Bool
}

protocol BacklogSyncing: Sendable {
    @discardableResult
    func sync() async -> BacklogSyncResult
}

/// Pulls the messages the server holds for this device and hands each to the ``MessageReceiving``. Advances the
/// high-water mark past a message once it is stored or recorded as one that can never be opened: holding the mark on
/// such a message would keep back every later one for good.
struct BacklogSync: BacklogSyncing {
    private static let log = Log.logger(category: "backlog")

    let client: MessageHistoryClient
    let receiver: any MessageReceiving
    let cursor: BacklogCursorStore
    let confirmations: any ConfirmationStore
    let expiry: any ExpiryStore
    let tokens: any AccessTokens

    @discardableResult
    func sync() async -> BacklogSyncResult {
        var explainsEarlierMessages = false
        // Read before the first request: the server may answer it before it has the history's last confirmations.
        let isBaseline: Bool
        do {
            isBaseline = try !confirmations.hasUnconfirmedHistory()
        } catch {
            return storeFailed("Reading the unconfirmed history failed", error)
        }
        var pageNumber = 0
        do {
            var hasMore = true
            while hasMore {
                pageNumber += 1
                let before = cursor.highWaterMark()
                let page = try await tokens.authorized {
                    try await client.fetchHistory(cursor: before, limit: 50, accessToken: $0)
                }
                guard receive(page.messages) else {
                    return BacklogSyncResult(outcome: .blocked, explainsEarlierMessages: false)
                }
                let moved = cursor.highWaterMark() != before
                // `advance` never throws: a mark that stayed behind the page's messages is how its failure shows.
                guard moved || page.messages.isEmpty else {
                    Self.log.error("The backlog cursor did not move past a page")
                    return BacklogSyncResult(outcome: .blocked, explainsEarlierMessages: false)
                }
                if !page.hasMore {
                    do {
                        try expiry.note(page.messagesExpiredAt, isBaseline: isBaseline)
                    } catch {
                        return storeFailed("Saving the expiry time failed", error)
                    }
                    explainsEarlierMessages = settleEarlierMessages(lastPage: page)
                }
                // An empty hasMore: true page is the server's fault, and would otherwise be fetched for ever.
                guard moved else { break }
                hasMore = page.hasMore
            }
        } catch {
            Self.log.error(
                "Backlog fetch failed page=\(pageNumber, privacy: .public) \(Log.kind(of: error), privacy: .public)")
            return BacklogSyncResult(outcome: .unreachable, explainsEarlierMessages: false)
        }
        return BacklogSyncResult(outcome: .completed, explainsEarlierMessages: explainsEarlierMessages)
    }

    private func storeFailed(_ failure: StaticString, _ error: any Error) -> BacklogSyncResult {
        Self.log.error(
            "\(String(describing: failure), privacy: .public) \(Log.kind(of: error), privacy: .public)")
        return BacklogSyncResult(outcome: .blocked, explainsEarlierMessages: false)
    }

    /// The first sync to reach the end of the backlog decides whether earlier messages are explained; none after it
    /// does. Returns whether to explain them now.
    private func settleEarlierMessages(lastPage: BacklogPage) -> Bool {
        guard !cursor.isToldAboutEarlierMessages() else { return false }
        cursor.markToldAboutEarlierMessages()
        return lastPage.hasMessagesForEarlierKeys
    }

    /// Receives each message in order and advances past it, whatever the outcome. Returns `false`, without going on,
    /// when the store failed: the receiver has logged that.
    private func receive(_ messages: [BacklogMessage]) -> Bool {
        for message in messages {
            do {
                _ = try receiver.receive(ReceivedMessage(message))
            } catch {
                return false
            }
            cursor.advance(to: message.cursor)
        }
        return true
    }
}
