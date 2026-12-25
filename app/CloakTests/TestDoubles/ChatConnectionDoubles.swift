import Foundation
import os
@testable import Cloak

extension ChatThreadViewModel {
    /// A chat over a ``ChatConnections`` of its own, whose connections all use `transport`.
    convenience init(
        recipient: ResolvedRecipient, myDeviceId: UInt32, repository: MessageRepository, mySub: String,
        bundleClient: PreKeyBundleClient, establisher: SessionEstablishing, crypto: MessageCrypting,
        keyChangeLog: any KeyChangeReading = NoKeyChanges(), transport: MessageTransport, tokens: any AccessTokens
    ) {
        self.init(
            recipient: recipient, repository: repository, mySub: mySub, crypto: crypto,
            keyChangeLog: keyChangeLog, connections: ChatConnections(
                services: ChatConnection.Services(
                    mySub: mySub, myDeviceId: myDeviceId, repository: repository, bundleClient: bundleClient,
                    establisher: establisher, crypto: crypto, tokens: tokens, background: FakeBackgroundTime()),
                clock: ManualClock(),
                makeTransport: { transport }))
    }
}

/// One contact's chat connections on fakes, over real storage. Each connection gets a transport of its own.
@MainActor
final class ConnectionScenario {
    let bob = ResolvedRecipient(sub: "bob", deviceId: 1)
    let repository: WatchedRepository
    let crypto: KeyedCrypto
    let bundles: HeldBundleClient
    let sessions: CountingSessions
    let background = WatchedBackgroundTime()
    /// Times the wait for receipts.
    let clock = ManualClock()
    let connections: ChatConnections

    /// - Parameters:
    ///   - transports: what the first connections use, in order.
    ///   - hasSession: whether messages can be encrypted without fetching keys, which waits for a release.
    init(
        _ transports: [ScriptedTransport], hasSession: Bool = true, crypto: KeyedCrypto = KeyedCrypto(),
        tokens: any AccessTokens = FakeAccessTokens()
    ) throws {
        self.crypto = crypto
        repository = try WatchedRepository()
        bundles = HeldBundleClient()
        sessions = CountingSessions(exists: hasSession)
        let queue = TransportQueue(transports)
        connections = ChatConnections(
            services: ChatConnection.Services(
                mySub: "alice", myDeviceId: 1, repository: repository, bundleClient: bundles,
                establisher: sessions, crypto: crypto, tokens: tokens,
                background: background),
            clock: clock,
            makeTransport: { queue.next() })
    }

    func connection() -> ChatConnection { connections.connection(for: bob) }

    func makeModel() -> ChatThreadViewModel {
        ChatThreadViewModel(
            recipient: bob, repository: repository, mySub: "alice", crypto: crypto,
            keyChangeLog: NoKeyChanges(), connections: connections)
    }

    /// Stores a message as the chat does and hands it to the connection.
    func send(_ messageId: String, over connection: ChatConnection) throws -> Task<Void, Never> {
        let content = MessageContent(sentAt: Date(timeIntervalSince1970: 10), text: messageId)
        try repository.save(StoredMessage(
            messageId: messageId, conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob", isMine: true,
            sentAt: content.sentAt, body: content.text, status: .sending))
        return Task { await connection.send(content, messageId: messageId) }
    }

    func storedStatuses() throws -> [MessageStatus] {
        try repository.loadThread(conversationId: ConversationKey.of(["alice", "bob"])).map(\.status)
    }
}

extension ChatThreadViewModel {
    /// Opens the chat and returns once its connection, over `transport`, is open. Cancel the result to leave.
    func open(over transport: ScriptedTransport) async -> Task<Void, Never> {
        let visit = Task { await start() }
        await transport.opened.wait(for: 1)
        return visit
    }
}

/// A contact whose keys never changed.
struct NoKeyChanges: KeyChangeReading {
    func changes(peerSub: String) throws -> [KeyChange] { [] }
}

/// Lets everything already queued on the main actor run.
@MainActor
func settle() async { await Task {}.value }

@MainActor
private final class TransportQueue {
    private var transports: [ScriptedTransport]

    init(_ transports: [ScriptedTransport]) { self.transports = transports }

    func next() -> ScriptedTransport { transports.isEmpty ? ScriptedTransport() : transports.removeFirst() }
}

/// Counts the runs that started and ended.
@MainActor
final class WatchedBackgroundTime: BackgroundTime {
    let started = EventCount()
    let ended = EventCount()

    nonisolated func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        await started.record()
        let value = try await work()
        await ended.record()
        return value
    }
}

/// Holds the key fetch until ``release()``.
@MainActor
final class HeldBundleClient: PreKeyBundleClient {
    let fetches = EventCount()
    private var held: CheckedContinuation<Void, Never>?

    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle {
        await withCheckedContinuation { continuation in
            held = continuation
            fetches.record()
        }
        return RemotePreKeyBundle(
            registrationId: 1, deviceId: 1, identityKey: "",
            signedPreKey: .init(keyId: 1, publicKey: "", signature: ""),
            oneTimePreKey: nil,
            kyberPreKey: .init(keyId: 1, publicKey: "", signature: ""))
    }

    func release() {
        held?.resume()
        held = nil
    }
}

/// Gives out "old", and holds its renewal to "new" until ``release()``.
@MainActor
final class HeldRenewal: AccessTokens {
    let renewals = EventCount()
    let renewed = EventCount()
    private var held: CheckedContinuation<Void, Never>?

    func token() async throws -> String { "old" }

    func token(replacing refused: String) async throws -> String {
        await withCheckedContinuation { continuation in
            held = continuation
            renewals.record()
        }
        renewed.record()
        return "new"
    }

    func release() {
        held?.resume()
        held = nil
    }
}

/// Counts the sessions set up. `exists` says whether there is one from the start.
final class CountingSessions: SessionEstablishing {
    private let exists: Bool
    private let count = OSAllocatedUnfairLock(initialState: 0)

    init(exists: Bool) { self.exists = exists }

    var established: Int { count.withLock { $0 } }

    func establishOutbound(with bundle: RemotePreKeyBundle, recipientSub: String) throws {
        count.withLock { $0 += 1 }
    }
    func replaceSession(with bundle: RemotePreKeyBundle, recipientSub: String) throws {}
    func storedKey(recipientSub: String, deviceId: UInt32) throws -> Data? { nil }
    func hasSession(recipientSub: String, deviceId: UInt32) -> Bool { exists || established > 0 }
}

/// Leaves the content readable, makes each message for the next of `keys`, and counts what it decrypts.
final class KeyedCrypto: MessageCrypting {
    private let state: OSAllocatedUnfairLock<(keys: [Data], decrypts: Int)>

    init(_ keys: [Data] = []) { state = OSAllocatedUnfairLock(initialState: (keys, 0)) }

    var decrypts: Int { state.withLock { $0.decrypts } }

    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        let key = state.withLock { $0.keys.isEmpty ? Data(count: 33) : $0.keys.removeFirst() }
        return EncryptedPayload(ciphertext: plaintext, type: .normal, recipientIdentityKey: key)
    }

    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32) throws
        -> Data {
        state.withLock { $0.decrypts += 1 }
        return ciphertext
    }
}
