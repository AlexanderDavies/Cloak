import Foundation
@testable import Cloak

/// Alice's connection to Bob, with real libsignal stores for both and a server that knows Bob's current keys. They
/// have chatted before, so Alice has a session.
@MainActor
final class KeyChangeScenario {
    let alice: Install
    let server: ContactServer
    let sessions: WatchedSessions
    let transport: ScriptedTransport
    let repository: WatchedRepository
    let background = WatchedBackgroundTime()
    let clock = ManualClock()
    let connection: ChatConnection
    /// Every status the open chat was told, as "id status".
    private(set) var reports: [String] = []
    private var visit: Task<Void, any Error>?

    init(holdsFirstSend: Bool = false) throws {
        let bob: Install
        (alice, bob) = try Install.chattingPair()
        server = ContactServer(contact: bob)
        sessions = WatchedSessions(alice.establisher)
        repository = try WatchedRepository()
        let transport = ScriptedTransport(holdsFirstSend: holdsFirstSend, receipt: nil)
        self.transport = transport
        transport.answerTo = { [server] in server.receive($0) }
        connection = ChatConnection(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1),
            services: ChatConnection.Services(
                mySub: "alice", myDeviceId: 1, repository: repository, bundleClient: server,
                establisher: sessions, crypto: alice.crypto, tokens: FakeAccessTokens(), background: background),
            transport: transport, clock: clock, onEnd: {})
        connection.onStatus = { [weak self] in self?.reports.append("\($0) \($1.rawValue)") }
    }

    func open() async {
        visit = Task { [connection] in try await connection.run() }
        await transport.opened.wait(for: 1)
    }

    /// Bob gets new keys, registered with the server.
    @discardableResult
    func bobReinstalls() throws -> Install {
        let bob = try Install("bob")
        server.contact = bob
        return bob
    }

    /// Stores a message as the chat does and hands it to the connection. Its text is its id.
    func send(_ messageId: String) throws -> Task<Void, Never> {
        let content = MessageContent(sentAt: Date(timeIntervalSince1970: 10), text: messageId)
        try repository.save(StoredMessage(
            messageId: messageId, conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob", isMine: true,
            sentAt: content.sentAt, body: content.text, status: .sending))
        return Task { [connection] in await connection.send(content, messageId: messageId) }
    }

    /// Hands messages over one after the other, once the one before is written and its receipt withheld.
    func sendWithoutReceipts(_ messageIds: String...) async throws -> [Task<Void, Never>] {
        server.withholdsReceipts = true
        var sends: [Task<Void, Never>] = []
        for messageId in messageIds {
            let sleeps = clock.sleeps.count
            sends.append(try send(messageId))
            await clock.sleeps.wait(for: sleeps + 1)
        }
        return sends
    }

    /// Gives the withheld receipts, all or the first few, and answers at once from then on. Returns when they have
    /// been handled.
    func giveReceipts(_ count: Int = .max) async {
        server.withholdsReceipts = false
        let given = server.withheld.prefix(count)
        server.withheld.removeFirst(given.count)
        let reads = transport.reads.count
        given.forEach { transport.answer($0.messageId, $0.outcome) }
        await transport.reads.wait(for: reads + given.count)
    }

    func storedStatuses() throws -> [MessageStatus] {
        try repository.loadThread(conversationId: ConversationKey.of(["alice", "bob"])).map(\.status)
    }

    var writtenIds: [String] { transport.sent.map(\.messageId) }
}

/// Answers for one contact as the real server does: a message made for another key than their registered one is
/// refused, any other is stored. Gives out the bundle of their current keys.
@MainActor
final class ContactServer: PreKeyBundleClient {
    struct Unavailable: Error {}

    var contact: Install { didSet { bundlesGiven = 0 } }
    /// Refuses messages for the current key too.
    var refusesEverything = false
    var isUnavailable = false
    var forgery: ForgedSignature?
    /// Whether each fetch waits for ``releaseFetch()``.
    var holdsFetches = false
    var withholdsReceipts = false
    var withheld: [MessageReceipt] = []
    let fetches = EventCount()
    private var stored: [(envelope: MessageEnvelope, contact: Install)] = []
    /// The bundles given for the current keys, each with a one-time prekey of its own. Bob's first is behind the chat
    /// that Alice and Bob had before.
    private var bundlesGiven = 1
    private var held: CheckedContinuation<Void, Never>?

    init(contact: Install) { self.contact = contact }

    /// Returns no outcome when the receipt is withheld.
    func receive(_ envelope: MessageEnvelope) -> MessageReceipt.Outcome? {
        let isCurrent = envelope.toIdentityKey == contact.identityKey.base64EncodedString()
        let outcome: MessageReceipt.Outcome = isCurrent && !refusesEverything ? .accepted : .recipientKeysChanged
        if outcome == .accepted { stored.append((envelope, contact)) }
        guard withholdsReceipts else { return outcome }
        withheld.append(MessageReceipt(messageId: envelope.messageId, outcome: outcome))
        return nil
    }

    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle {
        if holdsFetches {
            await withCheckedContinuation { continuation in
                held = continuation
                fetches.record()
            }
        } else {
            fetches.record()
        }
        guard !isUnavailable else { throw Unavailable() }
        defer { bundlesGiven += 1 }
        return contact.bundle(oneTimePreKey: bundlesGiven, forging: forgery)
    }

    func releaseFetch() {
        held?.resume()
        held = nil
    }

    /// Opens every stored message in the order it came, each with the keys it was accepted for, and returns the texts.
    /// Call once: a message opens only once.
    func openStored() throws -> [String] {
        try stored.map { envelope, contact in
            let ciphertext = Data(base64Encoded: envelope.ciphertext) ?? Data()
            let plaintext = try contact.crypto.decrypt(
                ciphertext, type: envelope.messageType, from: "alice", deviceId: 1)
            return try MessageContent.deserialize(plaintext).text
        }
    }
}

/// Real sessions that tell when one was replaced. Only a connection uses them, on the main actor.
@MainActor
final class WatchedSessions: SessionEstablishing {
    let replacements = EventCount()
    private nonisolated let sessions: SessionEstablisher

    init(_ sessions: SessionEstablisher) { self.sessions = sessions }

    nonisolated func establishOutbound(with bundle: RemotePreKeyBundle, recipientSub: String) throws {
        try sessions.establishOutbound(with: bundle, recipientSub: recipientSub)
    }

    nonisolated func replaceSession(with bundle: RemotePreKeyBundle, recipientSub: String) throws {
        MainActor.assumeIsolated { replacements.record() }
        try sessions.replaceSession(with: bundle, recipientSub: recipientSub)
    }

    nonisolated func hasSession(recipientSub: String, deviceId: UInt32) throws -> Bool {
        try sessions.hasSession(recipientSub: recipientSub, deviceId: deviceId)
    }

    nonisolated func storedKey(recipientSub: String, deviceId: UInt32) throws -> Data? {
        try sessions.storedKey(recipientSub: recipientSub, deviceId: deviceId)
    }
}
