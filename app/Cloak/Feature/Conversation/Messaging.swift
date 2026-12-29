import Observation
import OSLog

/// The signed-in user's messaging: one connection for every screen, with the queue, the fetches and the confirmations
/// that depend on it. It passes on what arrives and tells the screens through ``events``.
///
/// Its parts keep themselves alive while they wait, so it is over only after ``end()``.
@MainActor
final class Messaging {
    private static let log = Log.logger(category: "conversation")

    let events: MessageEvents
    let queue: OutgoingQueue
    private let connection: ServerConnection
    private let receiver: any MessageReceiving
    private let sync: SyncScheduler
    private let confirmations: ConfirmationSender
    /// Goes up each time the app comes to the front or leaves it.
    private var visit = 0
    /// The user has signed out.
    private(set) var hasEnded = false
    /// VoiceOver has said "Connecting…" since it last began to show.
    private var isConnectingAnnounced = false

    init(connection: ServerConnection, queue: OutgoingQueue, receiver: any MessageReceiving, sync: SyncScheduler,
         confirmations: ConfirmationSender, events: MessageEvents) {
        self.connection = connection
        self.queue = queue
        self.receiver = receiver
        self.sync = sync
        self.confirmations = confirmations
        self.events = events
        followConnection()
        followConnecting()
        queue.onState = { messageId, peerSub, state in
            events.post(.outgoing(messageId: messageId, peerSub: peerSub, state))
        }
        queue.onKeysReplaced = { events.post(.keysChanged(peerSub: $0)) }
        sync.onSynced = { [weak self] result in
            // It has queued one for each message it saved.
            self?.confirmationsAdded()
            events.post(.synced(result))
        }
    }

    /// Not connected, or not reaching the server, for 3 seconds.
    var showsConnecting: Bool { connection.hasBeenAwayLong || sync.hasBeenFailingLong }

    /// New messages can't be saved on this iPhone; it is tried again until it works.
    var isSavingBlocked: Bool { sync.isBlocked }

    /// Whether the screen in front is to say "Connecting…" aloud. True once for each time ``showsConnecting`` becomes
    /// true, whichever screen asks.
    func takeConnectingAnnouncement() -> Bool {
        guard showsConnecting, !isConnectingAnnounced else { return false }
        isConnectingAnnounced = true
        return true
    }

    private func followConnecting() {
        withObservationTracking {
            _ = showsConnecting
        } onChange: { [weak self] in
            // Called before the value changes, so look again afterwards.
            Task { @MainActor in
                self?.forgetEndedOutage()
                self?.followConnecting()
            }
        }
    }

    private func forgetEndedOutage() {
        if !showsConnecting { isConnectingAnnounced = false }
    }

    // MARK: - The app

    func enterForeground() {
        visit += 1
        do {
            try queue.resume()
        } catch {
            // The queue reads again by itself.
            Self.log.error("Queue read failed \(Log.kind(of: error), privacy: .public)")
        }
        connection.start()
        connection.connectNow()  // it may have been started, and be waiting before its next attempt
    }

    /// Closes the connection once the messages being tried have an answer. Call it in background time. When that ends
    /// first, iOS suspends the app with the connection still open. Nothing is lost: the messages stay in the queue, and
    /// this goes on when the app runs again.
    func enterBackground() async {
        visit += 1
        let leaving = visit
        await queue.finishTries()
        // The app may have come back meanwhile, and even left again, which then closes it.
        guard leaving == visit else { return }
        connection.stop()
        // Which it does not report.
        connectionClosed(.lost)
    }

    func signedInAgain() {
        queue.signedInAgain()
        connection.signedInAgain()
        guard connection.state == .open else { return }
        // A fetch under way may be the ended sign-in's, about to fail.
        Task { [sync] in
            await sync.run?.value
            await sync.syncNow()
        }
    }

    /// The user asks for new messages. Returns when they have been fetched, or at once while there is no connection:
    /// opening one fetches them.
    func refresh() async {
        if connection.state == .open { await sync.syncNow() } else { connection.connectNow() }
    }

    /// Something was queued to be confirmed: a message was saved, or the user was told of an unopened one.
    func confirmationsAdded() { confirmations.wake() }

    /// For good, as the user signs out: nothing is sent, requested, stored or told afterwards.
    func end() {
        hasEnded = true
        connection.end()
        queue.end()
        sync.end()
        confirmations.end()
    }

    // MARK: - The connection

    private func followConnection() {
        connection.onOpen = { [weak self] in self?.connectionOpened() }
        connection.onLoss = { [weak self] in self?.connectionClosed($0) }
        connection.onFrame = { [weak self] in self?.handle($0) }
    }

    private func connectionOpened() {
        queue.connectionOpened()
        sync.connectionChanged(isOpen: true)
        confirmations.connectionChanged(isOpen: true)
    }

    private func connectionClosed(_ loss: ConnectionLoss) {
        queue.connectionLost(loss)
        sync.connectionChanged(isOpen: false)
        confirmations.connectionChanged(isOpen: false)
    }

    private func handle(_ frame: InboundFrame) {
        switch frame {
        case .receipt(let receipt): queue.handle(receipt)
        case .message(let envelope): receive(envelope)
        }
    }

    private func receive(_ envelope: MessageEnvelope) {
        guard let senderSub = envelope.fromSub else {
            // Nothing says whose session it is for. It stays unconfirmed, so the backlog still has it.
            Self.log.error("Message without a sender messageId=\(envelope.messageId, privacy: .public)")
            return
        }
        do {
            switch try receiver.receive(ReceivedMessage(envelope, from: senderSub)) {
            case .saved(let message):
                confirmationsAdded()
                events.post(.received(message))
            case .alreadyStored:
                confirmationsAdded()
            case .unopenable:
                // One that the user was told of before is confirmed again.
                confirmationsAdded()
                events.post(.unopened(peerSub: senderSub))
            }
        } catch {
            // Logged by the receiver. Nothing has changed, so fetching it again brings it back.
            sync.storeFailed()
        }
    }
}
