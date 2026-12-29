import Foundation
import OSLog

/// What the queue needs of the app's connection.
@MainActor
protocol ServerLink: AnyObject {
    func send(_ envelope: MessageEnvelope) async throws
    /// Whether the connection is open and answers.
    func check() async -> Bool
}

extension ServerConnection: ServerLink {}

/// How far one of the user's messages is.
enum OutgoingState: Equatable, Sendable {
    /// For the connection, or for the contact's messages before it.
    case waiting
    case sending, sent
    case notSent(canTryAgain: Bool)
}

/// Sends the user's messages, each contact's in order through an ``OutgoingLane`` of its own. A message is saved before
/// anything else happens to it and stays in the store's queue until its result is saved there, so whatever interrupts
/// it, it goes on from there. Sending one twice is safe: the server keeps one copy of an id.
///
/// Until ``end()`` its waits keep it alive.
@MainActor
final class OutgoingQueue: OutgoingLaneOwner {
    struct Services {
        let mySub: String
        let myDeviceId: UInt32
        let store: any OutgoingMessageStore
        let crypto: any MessageCrypting
        let link: any ServerLink
        let background: any BackgroundTime
        let makeSession: (ResolvedRecipient) -> SessionSetup
    }

    /// The user has signed out.
    struct Ended: Error {}

    /// A message written over the current connection and not accepted yet.
    private struct Written {
        let messageId: String
        let peerSub: String
        /// How many times it was written without a receipt since. They come in the order of the writes.
        var unanswered = 0
    }

    private static let log = Log.logger(category: "conversation")
    private static let maximumAge: TimeInterval = 24 * 60 * 60
    private static let readAgainAfter = Duration.seconds(10)

    /// Called when a message's state changes, after the store.
    var onState: (@MainActor (_ messageId: String, _ peerSub: String, OutgoingState) -> Void)?
    /// Called when a contact's stored key was replaced, before a message is sent with the new one.
    var onKeysReplaced: (@MainActor (_ peerSub: String) -> Void)?

    private let services: Services
    private let clock: any Clock<Duration>
    private let now: () -> Date
    private var lanes: [String: OutgoingLane] = [:]
    /// Whether the store's queue has been read. Until then no new message is taken, or it would overtake the old ones.
    private var hasRead = false
    private(set) var isConnected = false
    /// The user is leaving the app, so no try is started until ``resume()``.
    private var isFinishing = false
    private var isEnded = false
    var maySend: Bool { !isFinishing }
    /// By id in lower case. Receipts come only on the connection that the message was written on.
    private var written: [String: Written] = [:]
    private let results: OutgoingResults
    /// The wait until the earliest message is 24 hours old, or until a failed read is repeated.
    private var look: Task<Void, Never>?
    private var holdsBackgroundTime = false
    /// Whoever waits until no message is being tried.
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    init(services: Services, clock: any Clock<Duration>, now: @escaping () -> Date) {
        self.services = services
        self.clock = clock
        self.now = now
        results = OutgoingResults(store: services.store)
    }

    // MARK: - The user's messages

    /// Reads the store; call at launch and whenever the app comes to the front. When reading fails, it is repeated
    /// after 10 seconds.
    func resume() throws {
        guard !isEnded else { return }
        isFinishing = false
        wakeIdleWaiters()
        defer { goOn() }
        try read()
    }

    /// Saves a message as the contact's last and sends it when its turn comes. Throws when it cannot be saved.
    /// - Parameter onSaved: called before the message's first ``onState``, which can come before this returns, and can
    ///   already be its result. Whoever shows the message adds it here, or would miss that.
    @discardableResult
    func add(
        _ text: String, to recipient: ResolvedRecipient, onSaved: (StoredMessage) -> Void = { _ in }
    ) throws -> StoredMessage {
        guard !isEnded else { throw Ended() }
        try readIfNeeded()
        let message = StoredMessage(
            messageId: UUID().uuidString.lowercased(),  // the one form the server returns
            conversationId: ConversationKey.of([services.mySub, recipient.sub]), peerSub: recipient.sub, isMine: true,
            sentAt: now(), body: text, status: .sending)
        try services.store.enqueue(message)
        onSaved(message)
        let lane = lane(for: recipient)
        lane.append(QueuedMessage(
            messageId: message.messageId, peerSub: recipient.sub, text: text, sentAt: message.sentAt,
            queuedAt: message.sentAt, tries: 0))
        lane.proceed()
        lookLater()
        return message
    }

    /// Puts a message that failed last in its contact's queue, as written now. Any other message stays as it is.
    func tryAgain(_ messageId: String) throws {
        guard !isEnded else { throw Ended() }
        try readIfNeeded()
        try results.saveUnsaved(for: messageId)
        guard try services.store.requeue(messageId: messageId, at: now()) else { return }
        // It is in the store's queue now, so a failed read is only repeated.
        readOrLog()
        lanes.values.first { $0.state(of: messageId) != nil }?.endKeyWait()
        goOn()
    }

    /// `nil` when it is not queued: the store has its result.
    func state(of messageId: String) -> OutgoingState? {
        for lane in lanes.values {
            if let state = lane.state(of: messageId) { return state }
        }
        return results.unsaved(messageId).flatMap(OutgoingState.init(result:))
    }

    // MARK: - The connection

    /// A new connection. Whatever was under way over an earlier one no longer counts.
    func connectionOpened() {
        guard !isEnded else { return }
        isConnected = true
        written = [:]
        if !hasRead { readOrLog() }
        for lane in lanes.values { lane.connectionOpened() }
        goOn()
    }

    /// Messages whose keys could not be fetched without a sign-in go on.
    func signedInAgain() {
        for lane in lanes.values { lane.signedInAgain() }
    }

    func connectionLost(_ loss: ConnectionLoss) {
        guard !isEnded else { return }
        isConnected = false
        for lane in lanes.values { lane.connectionLost(loss) }
    }

    /// "Accepted" counts whichever try it answers and whatever became of the message since: the server has it. Any
    /// other answer counts only for the latest try, while that is under way.
    func handle(_ receipt: MessageReceipt) {
        guard !isEnded else { return }
        let key = key(receipt.messageId)
        written[key]?.unanswered -= 1
        let answersLatest = written[key]?.unanswered == 0
        let lane = lanes.values.first { $0.state(of: receipt.messageId) != nil }
        switch receipt.outcome {
        case .accepted:
            if let lane { lane.accepted(receipt.messageId) } else { acceptedLate(receipt.messageId) }
            written[key] = nil
        case .rejected, .recipientKeysChanged:
            guard answersLatest, let lane else {
                Self.log.notice("Ignored a receipt messageId=\(receipt.messageId, privacy: .public)")
                return
            }
            Self.log.log(
                level: receipt.outcome == .rejected ? .error : .default,  // changed keys are expected
                """
                Message refused messageId=\(receipt.messageId, privacy: .public) \
                outcome=\(receipt.outcome.rawValue, privacy: .public)
                """)
            lane.refused(receipt)
        }
    }

    // MARK: - Leaving

    /// Starts no more tries, and returns when the messages being tried have an answer. Also returns when ``resume()``
    /// puts the queue back to work, so the caller looks where the app is before it closes the connection.
    func finishTries() async {
        guard !isEnded else { return }
        isFinishing = true
        await waitUntilIdle()
    }

    /// For good, as the user signs out: nothing more is sent, written or reported.
    func end() {
        isEnded = true
        look?.cancel()
        for lane in lanes.values { lane.end() }
        lanes = [:]
        wakeIdleWaiters()
    }

    /// The try under way for a contact. A test awaits it to know that the try is done.
    func currentTry(to peerSub: String) -> Task<Void, Never>? { lanes[peerSub]?.currentTry }

    // MARK: - Reading the store

    private func readIfNeeded() throws {
        guard !hasRead else { return }
        defer { goOn() }
        try read()
    }

    private func readOrLog() {
        do { try read() } catch {
            Self.log.error("Queue read failed, to be repeated \(Log.kind(of: error), privacy: .public)")
        }
    }

    /// Adds the store's messages that are not in a lane yet.
    private func read() throws {
        results.saveUnsaved()
        do {
            for message in try services.store.queued() where state(of: message.messageId) == nil {
                // One device for each contact until several are supported.
                lane(for: ResolvedRecipient(sub: message.peerSub, deviceId: 1)).append(message)
            }
            hasRead = true
        } catch {
            hasRead = false
            throw error
        }
    }

    private func lane(for recipient: ResolvedRecipient) -> OutgoingLane {
        if let lane = lanes[recipient.sub] { return lane }
        let session = services.makeSession(recipient)
        session.onReplaced = { [weak self] in self?.onKeysReplaced?(recipient.sub) }
        let lane = OutgoingLane(
            recipient: recipient, session: session, crypto: services.crypto, clock: clock, owner: self)
        lanes[recipient.sub] = lane
        return lane
    }

    // MARK: - What the lanes ask for

    func write(_ messageId: String, to recipient: ResolvedRecipient, _ payload: EncryptedPayload) async throws {
        let key = key(messageId)
        // Before the write, whose receipt can arrive before it returns.
        written[key, default: Written(messageId: messageId, peerSub: recipient.sub)].unanswered += 1
        try await services.link.send(MessageEnvelope(
            messageId: messageId, toSub: recipient.sub, toDeviceId: recipient.deviceId,
            fromDeviceId: services.myDeviceId, messageType: payload.type,
            conversationId: ConversationKey.of([services.mySub, recipient.sub]),
            ciphertext: payload.ciphertext.base64EncodedString(),
            toIdentityKey: payload.recipientIdentityKey.base64EncodedString()))
    }

    func writeFailed(_ messageId: String) { written[key(messageId)]?.unanswered -= 1 }

    func isConnectionWorking() async -> Bool { await services.link.check() }

    /// Nobody else says so when the connection was stopped.
    func connectionIsGone() { connectionLost(.lost) }

    func countFailure(of messageId: String, after known: Int) -> Int {
        results.countFailure(of: messageId, after: known)
    }

    func finished(_ message: QueuedMessage, as status: MessageStatus) {
        if status != .sent {
            Self.log.error(
                "Not sent messageId=\(message.messageId, privacy: .public) as=\(status.rawValue, privacy: .public)")
        }
        results.save(status, for: message.messageId)
        if let state = OutgoingState(result: status) { stateChanged(of: message, to: state) }
    }

    func stateChanged(of message: QueuedMessage, to state: OutgoingState) {
        guard !isEnded else { return }
        onState?(message.messageId, message.peerSub, state)
    }

    /// The message is not queued: it was marked not sent, or accepted before.
    private func acceptedLate(_ messageId: String) {
        guard results.save(.sent, for: messageId), let written = written[key(messageId)] else { return }
        Self.log.notice("Accepted late messageId=\(messageId, privacy: .public)")
        onState?(written.messageId, written.peerSub, .sent)
    }

    // MARK: - Age

    func isTooOld(_ message: QueuedMessage) -> Bool {
        now().timeIntervalSince(message.queuedAt) >= Self.maximumAge
    }

    /// Lets every lane do what it can now, and looks again later.
    private func goOn() {
        guard !isEnded else { return }
        for lane in lanes.values { lane.dropTooOld() }
        lookLater()
    }

    /// One wait for all: a message added meanwhile is due later, and a look too early only starts the next wait.
    private func lookLater() {
        guard !isEnded, look == nil || !hasRead else { return }
        look?.cancel()
        look = nil
        var delay = Self.readAgainAfter
        if hasRead {
            guard let oldest = lanes.values.compactMap(\.oldestQueuedAt).min() else { return }
            delay = .seconds(max(0, oldest.addingTimeInterval(Self.maximumAge).timeIntervalSince(now())))
        }
        let wait = clock.countdown(delay)
        look = Task {
            guard await wait() else { return }
            look = nil
            if !hasRead { readOrLog() }
            goOn()
        }
    }

    // MARK: - Tries under way

    private var isTrying: Bool { lanes.values.contains { $0.currentTry != nil } }

    /// Asks iOS for time while a message is being tried. Asked for when a try starts, not on leaving the app: by then
    /// it can be too late.
    func triesChanged() {
        guard isTrying else { return wakeIdleWaiters() }
        guard !holdsBackgroundTime else { return }
        holdsBackgroundTime = true
        // Throws nothing: the work does not.
        Task { [background = services.background] in
            try await background.run { await self.waitUntilIdle() }
            holdsBackgroundTime = false
            // One started while the time was given back.
            triesChanged()
        }
    }

    private func waitUntilIdle() async {
        guard isTrying else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private func wakeIdleWaiters() {
        let waiters = idleWaiters
        idleWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// Ids are compared ignoring case, as in the store: older builds wrote them in capitals.
    private func key(_ messageId: String) -> String { messageId.lowercased() }
}

extension OutgoingState {
    /// `nil` for `sending`, which is no result.
    init?(result status: MessageStatus) {
        switch status {
        case .sending: return nil
        case .sent: self = .sent
        case .failed: self = .notSent(canTryAgain: true)
        case .rejected: self = .notSent(canTryAgain: false)
        }
    }
}

extension Clock where Duration == Swift.Duration {
    /// A wait that ends `duration` from now, however late it is begun. It returns whether the time passed, rather than
    /// the wait being cancelled.
    func countdown(_ duration: Duration) -> @Sendable () async -> Bool {
        let end = now.advanced(by: duration)
        return {
            do {
                try await sleep(until: end, tolerance: nil)
            } catch {
                return false
            }
            return !Task.isCancelled
        }
    }
}
