import Foundation
import GRDB
import os
@testable import Cloak

/// Counts events, and lets a test wait for the count to reach a number. The wait ends with the test, so an event that
/// never comes fails on the time limit instead of hanging the suite.
@MainActor
final class EventCount {
    private(set) var count = 0
    var isEmpty: Bool { count < 1 }
    private var waiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func record() {
        count += 1
        waiters.filter { $0.target <= count }.forEach { $0.continuation.resume() }
        waiters.removeAll { $0.target <= count }
    }

    private func giveUp() {
        waiters.forEach { $0.continuation.resume() }
        waiters = []
    }

    func wait(for target: Int) async {
        guard count < target else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append((target, $0)) }
        } onCancel: {
            Task { @MainActor in self.giveUp() }
        }
    }
}

/// Answers each sync with the next outcome, then `.completed`. Each sync holds until ``release()`` when `gated`.
@MainActor
final class GatedSync: BacklogSyncing {
    let started = EventCount()
    private(set) var mostAtOnce = 0
    private var outcomes: [BacklogSyncOutcome]
    private let gated: Bool
    private var held: [CheckedContinuation<Void, Never>] = []

    init(_ outcomes: [BacklogSyncOutcome] = [], gated: Bool = false) {
        self.outcomes = outcomes
        self.gated = gated
    }

    func sync() async -> BacklogSyncResult {
        let outcome = outcomes.isEmpty ? .completed : outcomes.removeFirst()
        if gated {
            await withCheckedContinuation { continuation in
                held.append(continuation)
                mostAtOnce = max(mostAtOnce, held.count)
                started.record()
            }
        } else {
            started.record()
        }
        return BacklogSyncResult(outcome: outcome, explainsEarlierMessages: false)
    }

    func release() {
        let waiting = held
        held = []
        waiting.forEach { $0.resume() }
    }
}

/// A connection that accepts any token except `refused`, answered with 401, and stays open until ``drop()``. It
/// answers each message as told, by default with "accepted".
@MainActor
final class ScriptedTransport: MessageTransport {
    /// Every attempt, whether accepted or not.
    let attempts = EventCount()
    let opened = EventCount()
    /// Every message handed over, whether held or not.
    let writes = EventCount()
    /// Each time the chat asks for the next frame, so the one before it has been handled.
    let reads = EventCount()
    let readingEnded = EventCount()
    let disconnects = EventCount()
    /// Each frame given to whoever asked for it.
    let framesGiven = EventCount()
    /// Every ping, whether answered or not.
    let pings = EventCount()
    /// Each held ping that has been answered.
    let pingsAnswered = EventCount()
    private(set) var acceptedTokens: [String] = []
    private(set) var sent: [MessageEnvelope] = []
    private let refused: Set<String>
    private var failures: Int
    private var holdsNext: Bool
    /// The next message waits for ``release()``.
    var holdsNextSend: Bool
    /// Disconnecting waits for ``release()``.
    var holdsDisconnect = false
    private let receipt: MessageReceipt.Outcome?
    /// No message can be written, not even one held now.
    var failsSends: Bool
    /// Answers each written message instead of `receipt`, unless it returns `nil`.
    var answerTo: ((MessageEnvelope) -> MessageReceipt.Outcome?)?
    /// Called when asked for the frames, before giving them.
    var onSubscribe: (() -> Void)?
    /// Pings get no answer until ``answerPings()``.
    var holdsPings = false
    /// No ping can be written.
    var failsPings = false
    private var heldPings: [CheckedContinuation<Void, Never>] = []
    private var held: CheckedContinuation<Void, Never>?
    private var inboundContinuation: AsyncThrowingStream<InboundFrame, Error>.Continuation?
    /// Frames that arrived before the chat subscribed.
    private var early: [InboundFrame] = []

    /// - Parameters:
    ///   - failures: how many attempts fail for lack of a server.
    ///   - holdsFirst: the first attempt waits for ``release()``.
    ///   - holdsFirstSend: the first message waits for ``release()``.
    ///   - receipt: the answer to each message once it is written; none when `nil`, for ``answer(_:_:)`` to give.
    ///   - failsSends: no message can be written.
    init(refusing refused: Set<String> = [], failures: Int = 0, holdsFirst: Bool = false,
         holdsFirstSend: Bool = false, receipt: MessageReceipt.Outcome? = .accepted, failsSends: Bool = false) {
        self.refused = refused
        self.failures = failures
        holdsNext = holdsFirst
        holdsNextSend = holdsFirstSend
        self.receipt = receipt
        self.failsSends = failsSends
    }

    func connect(accessToken: String) async throws {
        if holdsNext {
            holdsNext = false
            await withCheckedContinuation { continuation in
                held = continuation
                attempts.record()
            }
        } else {
            attempts.record()
        }
        guard !refused.contains(accessToken) else { throw HTTPStatusError(status: 401) }
        guard failures == 0 else {
            failures -= 1
            throw URLError(.cannotConnectToHost)
        }
        acceptedTokens.append(accessToken)
    }

    func send(_ envelope: MessageEnvelope) async throws {
        if holdsNextSend {
            holdsNextSend = false
            await withCheckedContinuation { continuation in
                held = continuation
                writes.record()
            }
        } else {
            writes.record()
        }
        guard !acceptedTokens.isEmpty else { throw WebSocketTransportError.notConnected }
        guard !failsSends else { throw URLError(.networkConnectionLost) }
        sent.append(envelope)
        if let receipt = answerTo?(envelope) ?? receipt { answer(envelope.messageId, receipt) }
    }

    /// The chat subscribes once its connection is open.
    func inbound() async -> AsyncThrowingStream<InboundFrame, Error> {
        onSubscribe?()
        let (stream, continuation) = AsyncThrowingStream<InboundFrame, Error>.makeStream()
        inboundContinuation = continuation
        early.forEach { continuation.yield($0) }
        early = []
        continuation.onTermination = { [readingEnded] _ in Task { @MainActor in readingEnded.record() } }
        opened.record()
        return AsyncThrowingStream(unfolding: { @MainActor [reads, framesGiven] in
            reads.record()
            for try await frame in stream {
                framesGiven.record()
                return frame
            }
            return nil
        })
    }

    func disconnect() async {
        guard holdsDisconnect else { return disconnects.record() }
        await withCheckedContinuation { continuation in
            held = continuation
            disconnects.record()
        }
    }

    func ping() async throws {
        if holdsPings {
            await withCheckedContinuation { continuation in
                heldPings.append(continuation)
                pings.record()
            }
            pingsAnswered.record()
        } else {
            pings.record()
        }
        if failsPings { throw URLError(.networkConnectionLost) }
    }

    func answerPings() {
        heldPings.forEach { $0.resume() }
        heldPings = []
    }

    func deliver(_ envelope: MessageEnvelope) { receive(.message(envelope)) }

    func answer(_ messageId: String, _ outcome: MessageReceipt.Outcome) {
        receive(.receipt(MessageReceipt(messageId: messageId, outcome: outcome)))
    }

    private func receive(_ frame: InboundFrame) {
        if let inboundContinuation { inboundContinuation.yield(frame) } else { early.append(frame) }
    }

    func release() {
        held?.resume()
        held = nil
    }

    func drop() { endReading(throwing: URLError(.networkConnectionLost)) }

    /// The server closes the connection because of what it was sent.
    func closeByServer() { endReading(throwing: WebSocketTransportError.closedByServer) }

    /// The server closes the connection with this code, reported as `WebSocketMessageTransport` reports it.
    func close(code: Int) {
        endReading(throwing: WebSocketTransportError(closeCode: code) ?? URLError(.networkConnectionLost))
    }

    func endReading(throwing error: (any Error)?) { inboundContinuation?.finish(throwing: error) }
}

/// Serves `missed` to the new sign-in's token only, and the empty backlog to any other.
@MainActor
final class MissedMessagesClient: MessageHistoryClient {
    let fetches = EventCount()
    private var missed: [BacklogMessage]
    private let token: String

    init(_ missed: [BacklogMessage], for token: String) {
        self.missed = missed
        self.token = token
    }

    func fetchHistory(cursor: String?, limit: Int, accessToken: String) async throws -> BacklogPage {
        defer { fetches.record() }
        guard accessToken == token else { return BacklogPage(messages: [], hasMore: false) }
        defer { missed = [] }
        return BacklogPage(messages: missed, hasMore: false)
    }
}

/// Real storage that lets a test wait until a chat has read a given message from it, or the list its rows.
@MainActor
final class WatchedRepository: MessageRepository {
    private struct Waiter {
        let messageId: String
        let continuation: CheckedContinuation<Void, Never>
    }

    let listReads = EventCount()
    private let stored: GRDBMessageRepository
    private let state = OSAllocatedUnfairLock(initialState: (read: Set<String>(), waiters: [Waiter]()))

    convenience init() throws {
        try self.init(database: EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass"))
    }

    init(database: DatabaseQueue) throws { stored = try GRDBMessageRepository(database: database) }

    nonisolated func save(_ message: StoredMessage) throws { try stored.save(message) }
    nonisolated func contains(messageId: String) throws -> Bool { try stored.contains(messageId: messageId) }
    /// Only the list's view model reads this, on the main actor.
    nonisolated func latestPerConversation() throws -> [StoredMessage] {
        MainActor.assumeIsolated { listReads.record() }
        return try stored.latestPerConversation()
    }

    nonisolated func loadThread(conversationId: String) throws -> [StoredMessage] {
        let thread = try stored.loadThread(conversationId: conversationId)
        let ready = state.withLock { state -> [Waiter] in
            state.read.formUnion(thread.map(\.messageId))
            let ready = state.waiters.filter { state.read.contains($0.messageId) }
            state.waiters.removeAll { state.read.contains($0.messageId) }
            return ready
        }
        ready.forEach { $0.continuation.resume() }
        return thread
    }

    /// Ends with the test too, like ``EventCount/wait(for:)``.
    func waitUntilAChatReads(_ messageId: String) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isRead = state.withLock { state -> Bool in
                    if state.read.contains(messageId) { return true }
                    state.waiters.append(Waiter(messageId: messageId, continuation: continuation))
                    return false
                }
                if isRead { continuation.resume() }
            }
        } onCancel: {
            let waiting = state.withLock { state -> [Waiter] in
                defer { state.waiters = [] }
                return state.waiters
            }
            waiting.forEach { $0.continuation.resume() }
        }
    }
}

struct UnreachableBundleClient: PreKeyBundleClient {
    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle {
        throw URLError(.cannotConnectToHost)
    }
}

struct FixedLookup: UserLookupClient {
    let result: Result<ResolvedRecipient, UserLookupError>

    func lookup(handle: String, accessToken: String) async throws -> ResolvedRecipient { try result.get() }
}

/// Leaves the content readable in the ciphertext.
struct ReadableCrypto: MessageCrypting {
    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        EncryptedPayload(ciphertext: plaintext, type: .normal, recipientIdentityKey: Data())
    }
}
