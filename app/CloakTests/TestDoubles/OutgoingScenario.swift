import Foundation
import os
@testable import Cloak

/// Alice's outgoing queue over real storage, with a connection and a server that the test plays. The wall clock moves
/// with the manual clock, and by ``clockShift`` besides.
///
/// Once a message has been added, one sleep is under way for the 24 hours. A try that waits for its receipt, and the
/// wait for the next try, are a second one for each contact. The queue ends with the scenario, or its waits would keep
/// it and its database open after the test.
@MainActor
final class OutgoingScenario {
    /// What a session with a contact is made of.
    struct Keys {
        let crypto: any MessageCrypting
        let bundles: any PreKeyBundleClient
        let sessions: any SessionEstablishing
    }

    /// Shared with the queue's clock, which must not need the scenario: the queue ends a little later.
    @MainActor
    private final class Shift {
        var seconds: TimeInterval = 0
    }

    static let start = Date(timeIntervalSince1970: 1_000_000)

    let clock = ManualClock()
    let link = FakeServerLink()
    let background = WatchedBackgroundTime()
    let store: FlakyOutgoingStore
    let queue: OutgoingQueue
    /// How far the user has moved the iPhone's clock.
    var clockShift: TimeInterval {
        get { shift.seconds }
        set { shift.seconds = newValue }
    }
    private let shift: Shift
    /// Every change of state, as "text state".
    private(set) var reports: [String] = []
    private let reported = EventCount()
    /// The contacts whose keys were replaced.
    private(set) var keysReplaced: [String] = []

    /// - Parameters:
    ///   - store: an earlier launch's.
    ///   - connection: used instead of ``link``.
    init(store: FlakyOutgoingStore? = nil, keys: Keys = .ready, tokens: any AccessTokens = FakeAccessTokens(),
         connection: (any ServerLink)? = nil) throws {
        let store = try store ?? FlakyOutgoingStore()
        self.store = store
        let shift = Shift()
        self.shift = shift
        queue = OutgoingQueue(
            services: OutgoingQueue.Services(
                mySub: "alice", myDeviceId: 1, store: store, crypto: keys.crypto, link: connection ?? link,
                background: background,
                makeSession: { recipient in
                    SessionSetup(recipient: recipient, bundleClient: keys.bundles, establisher: keys.sessions,
                                 tokens: tokens, backoff: Backoff(jitter: { 1 }))
                }),
            clock: clock, now: { [clock] in Self.start + clock.now.offset.seconds + shift.seconds })
        link.clock = clock
        link.onReceipt = { [weak queue] in queue?.handle($0) }
        queue.onKeysReplaced = { [weak self] in self?.keysReplaced.append($0) }
        queue.onState = { [weak self] messageId, peerSub, state in
            guard let self else { return }
            let message = store.message(messageId)
            reports.append("\(message?.peerSub == peerSub ? message?.body ?? "?" : "?") \(state.name)")
            reported.record()
        }
    }

    deinit {
        Task { @MainActor [queue, link] in
            queue.end()
            link.release()
        }
    }

    // MARK: - The user

    @discardableResult
    func add(_ text: String, to contact: String = "bob") throws -> String {
        try queue.add(text, to: ResolvedRecipient(sub: contact, deviceId: 1)).messageId
    }

    /// Adds "m1" over an open connection, and returns once it waits for a receipt that does not come.
    func addUnanswered() async throws -> String {
        link.answer = { _ in nil }
        queue.connectionOpened()
        let id = try add("m1")
        await waitUntilAsleep()
        return id
    }

    // MARK: - Waiting

    func wait(for report: String, times: Int = 1) async {
        while reports.filter({ $0 == report }).count < times, !Task.isCancelled {
            await reported.wait(for: reported.count + 1)
        }
    }

    /// Returns once this many waits are under way.
    func waitUntilAsleep(_ count: Int = 2) async {
        while clock.sleeping != count, !Task.isCancelled { await Task.yield() }
    }

    /// Moves the time in steps of a second until this many messages have been written, and the last one is waiting for
    /// its receipt.
    func pass(untilWrites count: Int) async {
        while !Task.isCancelled {
            await waitUntilAsleep()
            guard link.writes.count < count else { return }
            clock.advance(by: .seconds(1))
        }
    }

    // MARK: - Looking

    /// The texts written, when they were written with ``Keys/ready`` keys.
    var sentTexts: [String] { link.sent.compactMap { $0.content?.text } }
    func status(_ messageId: String) -> MessageStatus? { store.message(messageId)?.status }
    func tries(_ messageId: String) throws -> Int? {
        try store.stored.queued().first { $0.messageId == messageId }?.tries
    }
}

extension OutgoingScenario.Keys {
    /// Every contact has a session, and the content stays readable.
    @MainActor static var ready: Self {
        Self(crypto: ReadableCrypto(), bundles: UnreachableBundleClient(), sessions: CountingSessions(exists: true))
    }
}

extension MessageEnvelope {
    /// What ``ReadableCrypto`` leaves readable.
    var content: MessageContent? {
        Data(base64Encoded: ciphertext).flatMap { try? MessageContent.deserialize($0) }
    }
}

extension OutgoingState {
    var name: String {
        switch self {
        case .waiting: "waiting"
        case .sending: "sending"
        case .sent: "sent"
        case .notSent(canTryAgain: true): "failed"
        case .notSent(canTryAgain: false): "rejected"
        }
    }
}

extension Duration {
    var seconds: TimeInterval { self / .seconds(1) }
}

/// A connection that takes every message and answers it as told, by default with "accepted".
@MainActor
final class FakeServerLink: ServerLink {
    /// Every message handed over, whether held or not.
    let writes = EventCount()
    let checks = EventCount()
    private(set) var sent: [MessageEnvelope] = []
    /// When each was sent.
    private(set) var times: [Duration] = []
    /// No receipt comes when it returns `nil`.
    var answer: (MessageEnvelope) -> MessageReceipt.Outcome? = { _ in .accepted }
    var onReceipt: ((MessageReceipt) -> Void)?
    /// The receipt comes before the write returns.
    var answersEarly = false
    var failsSends = false
    /// What a check finds.
    var isAlive = true
    /// Writes and checks wait for ``release()``.
    var holds = false
    weak var clock: ManualClock?
    private var held: [CheckedContinuation<Void, Never>] = []

    func send(_ envelope: MessageEnvelope) async throws {
        sent.append(envelope)
        times.append(clock?.now.offset ?? .zero)
        await pass(writes)
        guard !failsSends else { throw URLError(.networkConnectionLost) }
        guard let outcome = answer(envelope) else { return }
        let receipt = MessageReceipt(messageId: envelope.messageId, outcome: outcome)
        if answersEarly { onReceipt?(receipt) } else { Task { onReceipt?(receipt) } }
    }

    func check() async -> Bool {
        await pass(checks)
        return isAlive
    }

    func release() {
        let waiting = held
        held = []
        waiting.forEach { $0.resume() }
    }

    private func pass(_ event: EventCount) async {
        guard holds else { return event.record() }
        await withCheckedContinuation { continuation in
            held.append(continuation)
            event.record()
        }
    }
}

/// The real store, some of whose operations can be made to fail.
final class FlakyOutgoingStore: OutgoingMessageStore {
    enum Operation: CaseIterable { case enqueue, queued, recordTry, finish, requeue }
    struct Failure: Error {}

    let stored: GRDBMessageRepository
    private let state = OSAllocatedUnfairLock(initialState: (failing: Set<Operation>(), writes: 0))

    init(_ stored: GRDBMessageRepository? = nil) throws {
        self.stored = try stored ?? GRDBMessageRepository(
            database: EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass"))
    }

    var failing: Set<Operation> {
        get { state.withLock { $0.failing } }
        set { state.withLock { $0.failing = newValue } }
    }
    /// Every write asked for, whether it failed or not.
    var writes: Int { state.withLock { $0.writes } }

    func message(_ messageId: String) -> StoredMessage? {
        let threads = ["bob", "carol"].map { ConversationKey.of(["alice", $0]) }
        return threads.compactMap { try? stored.loadThread(conversationId: $0) }.joined()
            .first { $0.messageId == messageId }
    }

    func enqueue(_ message: StoredMessage) throws {
        try begin(.enqueue)
        try stored.enqueue(message)
    }
    func queued() throws -> [QueuedMessage] {
        try begin(.queued)
        return try stored.queued()
    }
    func recordTry(messageId: String) throws -> Int {
        try begin(.recordTry)
        return try stored.recordTry(messageId: messageId)
    }
    func finish(messageId: String, as status: MessageStatus) throws -> Bool {
        try begin(.finish)
        return try stored.finish(messageId: messageId, as: status)
    }
    func requeue(messageId: String, at now: Date) throws -> Bool {
        try begin(.requeue)
        return try stored.requeue(messageId: messageId, at: now)
    }

    private func begin(_ operation: Operation) throws {
        let fails = state.withLock { state in
            if operation != .queued { state.writes += 1 }
            return state.failing.contains(operation)
        }
        if fails { throw Failure() }
    }
}

/// Holds every key fetch until the test answers it.
@MainActor
final class HeldKeyServer: PreKeyBundleClient {
    let fetches = EventCount()
    private(set) var answered = 0
    private var held: [CheckedContinuation<Void, any Error>] = []

    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle {
        try await withCheckedThrowingContinuation { continuation in
            held.append(continuation)
            fetches.record()
        }
        return RemotePreKeyBundle(
            registrationId: 1, deviceId: 1, identityKey: "",
            signedPreKey: .init(keyId: 1, publicKey: "", signature: ""), oneTimePreKey: nil,
            kyberPreKey: .init(keyId: 1, publicKey: "", signature: ""))
    }

    /// Answers the oldest fetch without an answer.
    func answer(with error: (any Error)? = nil) {
        guard !held.isEmpty else { return }
        answered += 1
        let fetch = held.removeFirst()
        if let error { fetch.resume(throwing: error) } else { fetch.resume() }
    }
}
