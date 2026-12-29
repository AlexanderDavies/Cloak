import OSLog

/// What one screen tells the user of messages that couldn't be opened: how many, counting each once until
/// ``startAfresh()``. Telling owes their confirmations, after which the server deletes its last copies, so call
/// ``tell()`` only while the user can see the screen.
@MainActor
struct UnopenedTelling {
    private static let log = Log.logger(category: "conversation")

    /// Only this contact's messages, or everyone's when it is `nil`.
    private let peerSub: String?
    private let store: any UnopenedMessageStore
    private let messaging: Messaging
    /// The messages behind the count on the screen.
    private var shown: [String] = []

    init(from peerSub: String?, store: any UnopenedMessageStore, messaging: Messaging) {
        self.peerSub = peerSub
        self.store = store
        self.messaging = messaging
    }

    /// Adds the messages that the user has not been told of to the count, and marks exactly those as told. When that
    /// fails they stay in the count and are confirmed only after a later call has marked them.
    mutating func tell() {
        let untold: [String]
        do {
            untold = try store.untold(from: peerSub).map(\.messageId)
        } catch {
            Self.log.error("Unopened messages read failed \(Log.kind(of: error), privacy: .public)")
            return
        }
        guard !untold.isEmpty else { return }
        shown += untold.filter { !shown.contains($0) }
        do {
            try store.markTold(untold)
        } catch {
            Self.log.error("Unopened messages not marked told \(Log.kind(of: error), privacy: .public)")
            return
        }
        messaging.confirmationsAdded()
    }

    /// The user has left the screen.
    mutating func startAfresh() { shown = [] }

    /// - Parameter one: the words for a single message.
    func text(one: String) -> String? {
        switch shown.count {
        case 0: nil
        case 1: one
        default: "\(shown.count) messages couldn't be opened on this device and were skipped."
        }
    }
}
