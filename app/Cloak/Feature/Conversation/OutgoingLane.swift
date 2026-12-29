import Foundation
import OSLog

/// What a lane needs of the queue it is in.
@MainActor
protocol OutgoingLaneOwner: AnyObject {
    var isConnected: Bool { get }
    /// Whether tries may be started.
    var maySend: Bool { get }
    func isTooOld(_ message: QueuedMessage) -> Bool
    func write(_ messageId: String, to recipient: ResolvedRecipient, _ payload: EncryptedPayload) async throws
    /// The write that began last did not succeed, so no receipt will come for it.
    func writeFailed(_ messageId: String)
    func isConnectionWorking() async -> Bool
    /// A check found out that the connection has ended.
    func connectionIsGone()
    /// Returns how many tries have failed now.
    func countFailure(of messageId: String, after known: Int) -> Int
    func finished(_ message: QueuedMessage, as status: MessageStatus)
    func stateChanged(of message: QueuedMessage, to state: OutgoingState)
    /// A try may have started or ended.
    func triesChanged()
}

/// One contact's messages that have no result yet. Only the first is being sent; when it has its result, the next one
/// follows.
///
/// A try goes from the key check to the server's answer and is `current` until then. Whatever is still under way for it
/// checks that before acting, so it cannot affect a later try.
@MainActor
final class OutgoingLane {
    private struct Entry {
        let message: QueuedMessage
        var failures: Int
        /// A try was started since the message joined.
        var hasBegun = false
        /// The contact's keys were fetched because of this message over the current connection, which is done once:
        /// refused again, it fails.
        var hasFetchedKeys = false
        /// Set until the contact's new keys have been fetched.
        var fault: KeyFault?
        /// The state last told.
        var told: OutgoingState?
    }

    /// The contact's stored key does not do for a message.
    private struct KeyFault {
        /// The key it was refused for; `nil` when it could not even be encrypted.
        let key: Data?
    }

    @MainActor
    private final class Try {
        /// Ends when the next try may start.
        let pause: @Sendable () async -> Bool
        /// The contact's key the message was encrypted for.
        var key: Data?
        var isWritten = false
        /// The user has signed in again since it began, so a fetch that the ended sign-in fails is repeated at once.
        var isAfterNewSignIn = false
        var task: Task<Void, Never>?

        init(pause: @escaping @Sendable () async -> Bool) { self.pause = pause }
    }

    private static let log = Log.logger(category: "conversation")
    private static let receiptLimit = Duration.seconds(10)
    private static let maximumTries = 5
    /// How long after the start of a try the next one may start, by the failures before it.
    private static let gaps: [Duration] = [.seconds(10), .seconds(12), .seconds(16), .seconds(22)]

    private let recipient: ResolvedRecipient
    private let session: SessionSetup
    private let crypto: any MessageCrypting
    private let clock: any Clock<Duration>
    private weak var owner: (any OutgoingLaneOwner)?
    private var entries: [Entry] = []
    /// The try of the first message.
    private var current: Try?
    /// The wait for the first message's next try.
    private var pause: Task<Void, Never>?
    /// The wait before asking again for the contact's keys, which the server cannot hand out for now.
    private var keyWait: Task<Void, Never>?
    /// The first message needs the contact's keys, which cannot be fetched before the user signs in again.
    private var needsSignIn = false

    var currentTry: Task<Void, Never>? { current?.task }
    var oldestQueuedAt: Date? { entries.map(\.message.queuedAt).min() }

    init(recipient: ResolvedRecipient, session: SessionSetup, crypto: any MessageCrypting,
         clock: any Clock<Duration>, owner: any OutgoingLaneOwner) {
        self.recipient = recipient
        self.session = session
        self.crypto = crypto
        self.clock = clock
        self.owner = owner
    }

    // MARK: - The messages

    /// Call ``proceed()`` once all are added.
    func append(_ message: QueuedMessage) { entries.append(Entry(message: message, failures: message.tries)) }

    /// `nil` when the message is not in this lane.
    func state(of messageId: String) -> OutgoingState? { index(of: messageId).map(state(at:)) }

    /// Starts the first message's next try, unless something is in its way. Everything that changes the lane ends here.
    func proceed() {
        while let owner, owner.isConnected, owner.maySend, !needsSignIn, keyWait == nil, current == nil,
              pause == nil, let first = entries.first {
            guard let result = resultWithoutTrying(first, owner) else {
                start(first)
                break
            }
            finish(first, as: result)
        }
        tellStates()
        owner?.triesChanged()
    }

    /// Every message that is 24 hours old fails, whether its turn has come or not.
    func dropTooOld() {
        while let owner, let old = entries.first(where: { owner.isTooOld($0.message) }) { finish(old, as: .failed) }
        proceed()
    }

    /// For good.
    func end() {
        abandonTry()
        pause?.cancel()
        endKeyWait()
        entries = []
    }

    private func resultWithoutTrying(_ entry: Entry, _ owner: any OutgoingLaneOwner) -> MessageStatus? {
        if owner.isTooOld(entry.message) || entry.failures >= Self.maximumTries { return .failed }
        return entry.message.content.isTooLong ? .rejected : nil
    }

    /// Takes the message out of the lane and, if it is the first, ends what is under way for it.
    private func finish(_ entry: Entry, as status: MessageStatus) {
        guard let index = index(of: entry.message.messageId) else { return }
        if index == 0 {
            abandonTry()
            pause?.cancel()
            pause = nil
            // The next one may do without new keys.
            needsSignIn = false
            endKeyWait()
        }
        entries.remove(at: index)
        owner?.finished(entry.message, as: status)
    }

    // MARK: - States

    private func state(at index: Int) -> OutgoingState {
        guard index == 0, !needsSignIn, keyWait == nil, let owner, owner.isConnected else { return .waiting }
        // Between two tries it is still being sent, unless there will be none for now.
        return current != nil || (entries[0].hasBegun && owner.maySend) ? .sending : .waiting
    }

    /// Looks again after each, because whoever is told can change the lane.
    private func tellStates() {
        while let owner, let index = entries.indices.first(where: { entries[$0].told != state(at: $0) }) {
            let state = state(at: index)
            entries[index].told = state
            owner.stateChanged(of: entries[index].message, to: state)
        }
    }

    // MARK: - What happens meanwhile

    /// Whatever was under way over an earlier connection no longer counts, nor do keys fetched then: the contact may
    /// have changed them again since. A new connection proves that the user is signed in.
    func connectionOpened() {
        needsSignIn = false
        endKeyWait()
        if !entries.isEmpty { entries[0].hasFetchedKeys = false }
        connectionLost(.lost)
    }

    func signedInAgain() {
        needsSignIn = false
        endKeyWait()
        current?.isAfterNewSignIn = true
        proceed()
    }

    /// Only a message that the server may have closed the connection for has failed.
    func connectionLost(_ loss: ConnectionLoss) {
        if let current, loss == .closedByServer, current.isWritten {
            countFailure(of: current)
        } else {
            abandonTry()
            proceed()
        }
    }

    func accepted(_ messageId: String) {
        guard let index = index(of: messageId) else { return }
        finish(entries[index], as: .sent)
        proceed()
    }

    /// An answer to the latest write, other than "accepted".
    func refused(_ receipt: MessageReceipt) {
        guard let current, current.isWritten, let first = entries.first, index(of: receipt.messageId) == 0 else {
            return
        }
        if receipt.outcome == .recipientKeysChanged { return recoverKeys(of: current) }
        finish(first, as: .rejected)
        proceed()
    }

    // MARK: - Trying

    private func start(_ first: Entry) {
        let gap = Self.gaps[min(first.failures, Self.gaps.count - 1)]
        entries[0].hasBegun = true
        run(Try(pause: clock.countdown(gap)), fetchingKeys: needsNewKeys)
    }

    private func run(_ attempt: Try, fetchingKeys: Bool) {
        current = attempt
        attempt.task = Task { await run(attempt, fetchingKeys: fetchingKeys) }
    }

    private func run(_ attempt: Try, fetchingKeys: Bool) async {
        do {
            try await setUpSession(for: attempt, fetchingKeys: fetchingKeys)
            guard isCurrent(attempt) else { return }
            guard let payload = try encrypted(entries[0].message) else { return recoverKeys(of: attempt) }
            attempt.key = payload.recipientIdentityKey
            try await write(payload, for: attempt)
        } catch RenewalError.rejected {
            guard isCurrent(attempt) else { return }
            signInEnded(during: attempt)
        } catch let error as KeysUnavailable {
            guard isCurrent(attempt) else { return }
            waitForKeys(error)
        } catch {
            guard isCurrent(attempt) else { return }
            Self.log.error(
                """
                Try failed messageId=\(self.entries[0].message.messageId, privacy: .public) \
                \(Log.kind(of: error), privacy: .public)
                """)
            await failed(attempt)
        }
    }

    /// `nil` when the contact's stored key is not the session's.
    private func encrypted(_ message: QueuedMessage) throws -> EncryptedPayload? {
        do {
            return try crypto.encrypt(
                try message.content.serialized(), to: recipient.sub, deviceId: recipient.deviceId)
        } catch is IdentityKeyMismatchError {
            return nil
        }
    }

    /// Returns once the receipt has come or is overdue. A write that hangs ends with its connection, which is checked
    /// all the time.
    private func write(_ payload: EncryptedPayload, for attempt: Try) async throws {
        let messageId = entries[0].message.messageId
        attempt.isWritten = true
        do {
            try await owner?.write(messageId, to: recipient, payload)
        } catch {
            // Without a write, its receipt may have come before.
            if isCurrent(attempt) { owner?.writeFailed(messageId) }
            throw error
        }
        guard isCurrent(attempt) else { return }
        // Whatever ends this try cancels the wait.
        guard await clock.countdown(Self.receiptLimit)() else { return }
        Self.log.error("No receipt in time messageId=\(messageId, privacy: .public)")
        await failed(attempt)
    }

    /// Being without a connection is no failure, so a try fails only if the connection still works.
    private func failed(_ attempt: Try) async {
        let isWorking = await owner?.isConnectionWorking() ?? false
        guard isCurrent(attempt) else { return }
        if isWorking { countFailure(of: attempt) } else { owner?.connectionIsGone() }
    }

    private func countFailure(of attempt: Try) {
        abandonTry()
        let first = entries[0]
        entries[0].failures = owner?.countFailure(of: first.message.messageId, after: first.failures) ?? first.failures
        if entries[0].failures >= Self.maximumTries {
            finish(entries[0], as: .failed)
        } else {
            pause = Task {
                guard await attempt.pause() else { return }
                pause = nil
                proceed()
            }
        }
        proceed()
    }

    private func isCurrent(_ attempt: Try) -> Bool { current === attempt }

    private func abandonTry() {
        current?.task?.cancel()
        current = nil
        session.cancelFetch()
    }

    private func index(of messageId: String) -> Int? {
        entries.firstIndex { $0.message.messageId.caseInsensitiveCompare(messageId) == .orderedSame }
    }
}

// MARK: - The contact's keys

extension OutgoingLane {
    /// Makes sure that there is a session with the contact, a new one with new keys when `fetchingKeys`.
    private func setUpSession(for attempt: Try, fetchingKeys: Bool) async throws {
        if fetchingKeys {
            try await session.replace()
            guard isCurrent(attempt) else { return }
            entries[0].hasFetchedKeys = true
            entries[0].fault = nil
        } else if try await session.ensure(), isCurrent(attempt) {
            entries[0].hasFetchedKeys = true
        }
    }

    /// The message can't be opened, or not even encrypted, with the contact's stored key. It goes out again with the
    /// contact's new keys, still as the same try.
    private func recoverKeys(of attempt: Try) {
        guard !entries[0].hasFetchedKeys else {
            Self.log.error("Refused again messageId=\(self.entries[0].message.messageId, privacy: .public)")
            finish(entries[0], as: .failed)
            return proceed()
        }
        entries[0].fault = KeyFault(key: attempt.key)
        abandonTry()
        run(Try(pause: attempt.pause), fetchingKeys: needsNewKeys)
    }

    private var needsNewKeys: Bool {
        guard let fault = entries.first?.fault else { return false }
        // The contact may have written since, which brings their new key.
        return fault.key.map(session.usesKey) ?? true
    }

    /// The keys could not be fetched because the user is signed out, which is no failure of the message.
    private func signInEnded(during attempt: Try) {
        Self.log.notice("Needs a sign-in messageId=\(self.entries[0].message.messageId, privacy: .public)")
        abandonTry()
        needsSignIn = !attempt.isAfterNewSignIn
        proceed()
    }

    /// The server is in an outage, which is no failure of the message either.
    private func waitForKeys(_ outage: KeysUnavailable) {
        Self.log.notice(
            """
            Keys unavailable for now messageId=\(self.entries[0].message.messageId, privacy: .public) \
            \(Log.kind(of: outage.answer), privacy: .public)
            """)
        abandonTry()
        let wait = clock.countdown(outage.wait)
        keyWait = Task {
            // Cancelled just as the time passed, it may have been replaced already.
            guard await wait(), !Task.isCancelled else { return }
            keyWait = nil
            proceed()
        }
        proceed()
    }

    /// Ends the wait before asking again for the contact's keys. Call ``proceed()`` or ``dropTooOld()`` afterwards.
    func endKeyWait() {
        keyWait?.cancel()
        keyWait = nil
    }
}

private extension QueuedMessage {
    var content: MessageContent { MessageContent(sentAt: sentAt, text: text) }
}
