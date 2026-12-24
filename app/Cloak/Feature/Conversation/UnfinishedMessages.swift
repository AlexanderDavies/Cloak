import Foundation

/// The messages handed to one connection that have no result yet, oldest first, and who waits for them.
@MainActor
final class UnfinishedMessages {
    /// How far a message is. It is tried at most twice.
    enum Progress { case waiting, firstTry, refused, secondTry }

    struct Message {
        let id: String
        let content: MessageContent
        fileprivate(set) var progress = Progress.waiting
        /// The contact's key that the latest try was made for. None when it could not be encrypted.
        fileprivate(set) var key: Data?
        /// New keys were fetched to recover this message, which is done once.
        fileprivate(set) var hasUsedItsFetch = false
    }

    private var messages: [Message] = []
    /// The ``waitForResult(of:)`` calls.
    private var resultWaiters: [String: CheckedContinuation<Void, Never>] = [:]
    /// The background time held, waiting for the last message.
    private var emptyWaiter: CheckedContinuation<Void, Never>?
    /// The recovery round, waiting for the first tries' answers.
    private var answerWaiter: CheckedContinuation<Void, Never>?

    var isEmpty: Bool { messages.isEmpty }
    var ids: [String] { messages.map(\.id) }
    var refused: [Message] { messages.filter { $0.progress == .refused } }
    /// Whether a first try still has neither its answer nor its deadline behind it.
    var hasFirstTryUnanswered: Bool { messages.contains { $0.progress == .firstTry } }

    subscript(id: String) -> Message? { messages.first { $0.id == id } }

    func add(_ content: MessageContent, id: String) { messages.append(Message(id: id, content: content)) }

    /// Counts a try, made for `key`, and returns which one it is.
    func startTry(_ id: String, for key: Data) -> Progress {
        let isSecond = self[id]?.progress == .refused
        update(id) {
            $0.progress = isSecond ? .secondTry : .firstTry
            $0.key = key
        }
        return isSecond ? .secondTry : .firstTry
    }

    /// The first try failed because of the contact's keys, and the message waits for the second.
    func markRefused(_ id: String) {
        update(id) { $0.progress = .refused }
        wake(&answerWaiter)
    }

    /// The second try could not be encrypted either, so it does not count.
    func forgetKey(_ id: String) { update(id) { $0.key = nil } }

    func markFetchUsed(_ id: String) { update(id) { $0.hasUsedItsFetch = true } }

    /// Removes a message that has its result. Its waiters hear of that from ``wakeWaiters(for:)``.
    /// - Returns: whether it was there.
    func remove(_ id: String) -> Bool {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return false }
        messages.remove(at: index)
        return true
    }

    func wakeWaiters(for id: String) {
        resultWaiters.removeValue(forKey: id)?.resume()
        wake(&answerWaiter)
        if isEmpty { wake(&emptyWaiter) }
    }

    func waitForResult(of id: String) async {
        guard self[id] != nil else { return }
        await withCheckedContinuation { resultWaiters[id] = $0 }
    }

    func waitUntilEmpty() async {
        while !isEmpty { await withCheckedContinuation { emptyWaiter = $0 } }
    }

    /// Returns when a message was refused or has its result.
    func waitForAnswer() async {
        await withCheckedContinuation { answerWaiter = $0 }
    }

    private func update(_ id: String, _ change: (inout Message) -> Void) {
        if let index = messages.firstIndex(where: { $0.id == id }) { change(&messages[index]) }
    }

    private func wake(_ waiter: inout CheckedContinuation<Void, Never>?) {
        waiter?.resume()
        waiter = nil
    }
}
