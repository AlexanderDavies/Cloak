import OSLog

/// Sends messages again that could not be opened with the keys they were made for, because the contact has new ones.
///
/// One round at a time: new messages are held back; the new keys are fetched, unless the app has them already; every
/// first try gets its answer or its deadline; then the refused messages go out again, in their first order, and the
/// held ones after them. Each message has one key fetch and one second try.
@MainActor
final class KeyChangeRecovery {
    private static let log = Log.logger(category: "conversation")

    /// Encrypts and writes a refused message again.
    var sendAgain: ((UnfinishedMessages.Message) async throws -> Void)?
    /// Gives a message its result: it failed.
    var fail: ((String) -> Void)?

    private let messages: UnfinishedMessages
    private let queue: SendQueue
    private let session: SessionSetup
    private var round: Task<Void, Never>?

    init(messages: UnfinishedMessages, queue: SendQueue, session: SessionSetup) {
        self.messages = messages
        self.queue = queue
        self.session = session
    }

    /// The server refused the message because of its key, or it could not be encrypted because the stored key is not
    /// the session's. The message joins the running round or starts one, unless it has had its second try or its fetch.
    func refused(_ messageId: String) {
        guard let message = messages[messageId], message.progress != .refused else { return }
        guard message.progress != .secondTry, !(message.hasUsedItsFetch && needsNewKeys(message)) else {
            Self.log.error("Refused again messageId=\(messageId, privacy: .public)")
            fail?(messageId)
            return
        }
        messages.markRefused(messageId)
        guard round == nil else { return }
        Self.log.notice("Recovering from changed keys messageId=\(messageId, privacy: .public)")
        queue.hold()
        round = Task { await runRound() }
    }

    /// The connection has ended and its messages have their result, so the round has nothing left to do.
    func end() { round?.cancel() }

    private func runRound() async {
        while let next = messages.refused.first {
            if messages.refused.contains(where: { !$0.hasUsedItsFetch && needsNewKeys($0) }) {
                await replaceSession()
            } else if messages.hasFirstTryUnanswered {
                await messages.waitForAnswer()
            } else {
                await trySecondTime(next)
            }
        }
        round = nil
        queue.release()
    }

    /// Fetches the keys once for every refused message, or fails them all.
    private func replaceSession() async {
        do {
            try await session.replace()
            for message in messages.refused { messages.markFetchUsed(message.id) }
        } catch {
            for message in messages.refused { giveUp(message, after: error) }
        }
    }

    private func trySecondTime(_ message: UnfinishedMessages.Message) async {
        do {
            try await sendAgain?(message)
        } catch is IdentityKeyMismatchError where !message.hasUsedItsFetch {
            messages.forgetKey(message.id)
        } catch {
            giveUp(message, after: error)
        }
    }

    private func giveUp(_ message: UnfinishedMessages.Message, after error: any Error) {
        guard messages[message.id] != nil else { return }  // it failed with its connection
        Self.log.error(
            "Recovery failed messageId=\(message.id, privacy: .public) \(Log.kind(of: error), privacy: .public)")
        fail?(message.id)
    }

    /// Not when the message was made for a key that has been replaced since: the contact may have written first.
    private func needsNewKeys(_ message: UnfinishedMessages.Message) -> Bool {
        guard let key = message.key else { return true }
        return session.usesKey(key)
    }
}
