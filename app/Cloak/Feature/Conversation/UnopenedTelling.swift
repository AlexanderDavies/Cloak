/// How many messages couldn't be opened. Telling owes their confirmations, after which the server deletes its last
/// copies.
typealias UnopenedTelling = NoticeTelling<String>

extension UnopenedTelling {
    /// - Parameter peerSub: only this contact's messages, or everyone's when it is `nil`.
    convenience init(from peerSub: String?, store: any UnopenedMessageStore, messaging: Messaging,
                     clock: any Clock<Duration>, canBeSeen: @escaping @MainActor () -> Bool) {
        self.init(
            clock: clock, canBeSeen: { !messaging.hasEnded && canBeSeen() },
            untold: { try store.untold(from: peerSub).map(\.messageId) },
            markTold: {
                try store.markTold($0)
                messaging.confirmationsAdded()
            })
    }

    /// - Parameter one: the words for a single message.
    func text(one: String) -> String? {
        switch shown.count {
        case 0: nil
        case 1: one
        default: "\(shown.count) messages couldn't be opened on this device and were skipped."
        }
    }
}
