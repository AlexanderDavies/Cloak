@testable import Cloak

extension ConfirmationStore {
    /// The ids owed, however often each was queued.
    func pendingIds(limit: Int = 200) throws -> [String] { try pending(limit: limit).map(\.messageId) }

    /// As if the server had answered for everything queued under these ids.
    func confirmed(_ messageIds: [String]) throws {
        let ids = messageIds.map { $0.lowercased() }
        try remove(try pending(limit: 1000).filter { ids.contains($0.messageId) })
    }
}
