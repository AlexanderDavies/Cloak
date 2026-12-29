/// Something that happened to the user's messages, for the screens to follow.
enum MessageEvent: Equatable, Sendable {
    /// Saved, whether or not a screen shows it.
    case received(StoredMessage)
    case outgoing(messageId: String, peerSub: String, OutgoingState)
    /// A message from this contact can never be opened.
    case unopened(peerSub: String)
    case keysChanged(peerSub: String)
    /// A fetch of missed messages has ended, and may have saved some.
    case synced(BacklogSyncResult)
}

/// Tells whoever observes it of every ``MessageEvent``.
@MainActor
final class MessageEvents {
    private struct Observer {
        weak var owner: AnyObject?
        let handler: @MainActor (MessageEvent) -> Void
    }

    private var observers: [Observer] = []

    /// Calls `handler` for each event from now on, for as long as `owner` lives. An owner has one handler, its
    /// latest.
    func observe(_ owner: AnyObject, _ handler: @escaping @MainActor (MessageEvent) -> Void) {
        observers.removeAll { $0.owner == nil || $0.owner === owner }
        observers.append(Observer(owner: owner, handler: handler))
    }

    func post(_ event: MessageEvent) {
        observers.removeAll { $0.owner == nil }
        for observer in observers where observer.owner != nil { observer.handler(event) }
    }
}
