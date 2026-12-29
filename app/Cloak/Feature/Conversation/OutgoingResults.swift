import OSLog

/// Saves what became of the messages in the queue. A result that the store does not take is kept here and saved later:
/// until then the store still has the message in its queue.
@MainActor
final class OutgoingResults {
    private static let log = Log.logger(category: "conversation")

    private let store: any OutgoingMessageStore
    /// By id in lower case.
    private var unsaved: [String: MessageStatus] = [:]

    init(store: any OutgoingMessageStore) { self.store = store }

    /// A result not saved yet.
    func unsaved(_ messageId: String) -> MessageStatus? { unsaved[messageId.lowercased()] }

    /// Returns whether it changed the message, or will once it can be saved.
    @discardableResult
    func save(_ status: MessageStatus, for messageId: String) -> Bool {
        let isChanged = saveOrKeep(status, for: messageId)
        // The store takes results again, perhaps the earlier ones too.
        if unsaved(messageId) == nil { saveUnsaved() }
        return isChanged
    }

    func saveUnsaved() {
        for (messageId, status) in unsaved { saveOrKeep(status, for: messageId) }
    }

    /// Throws when a result of this message still cannot be saved.
    func saveUnsaved(for messageId: String) throws {
        if let status = unsaved(messageId) { _ = try saveNow(status, for: messageId) }
    }

    @discardableResult
    private func saveOrKeep(_ status: MessageStatus, for messageId: String) -> Bool {
        do {
            return try saveNow(status, for: messageId)
        } catch {
            Self.log.error(
                """
                Result not saved messageId=\(messageId, privacy: .public) \
                status=\(status.rawValue, privacy: .public) \(Log.kind(of: error), privacy: .public)
                """)
            unsaved[messageId.lowercased()] = status
            return true
        }
    }

    /// Returns how many tries have failed now. Counts here too, so that a failing store does not make them endless.
    func countFailure(of messageId: String, after known: Int) -> Int {
        do {
            return max(try store.recordTry(messageId: messageId), known + 1)
        } catch {
            Self.log.error(
                "Try not saved messageId=\(messageId, privacy: .public) \(Log.kind(of: error), privacy: .public)")
            return known + 1
        }
    }

    private func saveNow(_ status: MessageStatus, for messageId: String) throws -> Bool {
        let isChanged = try store.finish(messageId: messageId, as: status)
        unsaved[messageId.lowercased()] = nil
        return isChanged
    }
}
