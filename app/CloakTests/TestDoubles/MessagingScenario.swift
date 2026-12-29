import Foundation
import GRDB
@testable import Cloak

/// Alice's whole messaging over a real database, on fakes at the network's edge: a scripted transport for each
/// connection, and a backlog and confirmations that the test answers. The messaging ends with the scenario, or its
/// waits would keep it and its database open after the test.
@MainActor
final class MessagingScenario {
    let clock = ManualClock()
    let network = FakeNetworkReturn()
    let database: DatabaseQueue
    /// What the screens read.
    let repository: WatchedRepository
    let store: FlakyOutgoingStore
    let confirmations: GRDBConfirmationStore
    let unopened: GRDBUnopenedMessageStore
    let expiry: GRDBExpiryStore
    /// What the screens are told of the app: uncovered, unless the test says otherwise.
    var isAppInFront: @MainActor () -> Bool = { true }
    let saved = FakeSavedMessagesClient()
    let sync: SyncScheduler
    let connection: ServerConnection
    let messaging: Messaging
    /// Every event so far.
    private(set) var events: [MessageEvent] = []
    let now: () -> Date
    private let tokens: any AccessTokens
    private let line: TransportLine

    var queue: OutgoingQueue { messaging.queue }
    /// Each transport made, so each attempt to connect.
    var made: EventCount { line.made }

    /// - Parameters:
    ///   - transports: for the first attempts; `makeLater` makes the ones after them.
    ///   - database: by default an empty one.
    ///   - receiver: by default one that reads the content straight from the ciphertext.
    ///   - backlog: by default an empty one.
    ///   - start: when the wall clock starts.
    init(_ transports: [ScriptedTransport] = [], then makeLater: @escaping () -> ScriptedTransport = { .init() },
         database: DatabaseQueue? = nil, keys: OutgoingScenario.Keys = .ready,
         receiver: (any MessageReceiving)? = nil, backlog: any BacklogSyncing = GatedSync(),
         tokens: any AccessTokens = FakeAccessTokens(), start: Date = OutgoingScenario.start) throws {
        self.tokens = tokens
        let database = try database ?? EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
        self.database = database
        repository = try WatchedRepository(database: database)
        let store = try FlakyOutgoingStore(GRDBMessageRepository(database: database))
        self.store = store
        confirmations = GRDBConfirmationStore(database: database)
        unopened = GRDBUnopenedMessageStore(database: database)
        expiry = GRDBExpiryStore(database: database)
        now = { [clock] in start + clock.now.offset.seconds }
        let line = TransportLine(transports, then: makeLater)
        self.line = line
        connection = ServerConnection(
            makeTransport: { line.next() }, tokens: tokens, network: network, clock: clock,
            backoff: Backoff(jitter: { 1 }))
        sync = SyncScheduler(sync: backlog, clock: clock, backoff: Backoff(jitter: { 1 }))
        messaging = Messaging(
            connection: connection,
            queue: OutgoingQueue(
                services: OutgoingQueue.Services(
                    mySub: "alice", myDeviceId: 1, store: store, crypto: keys.crypto, link: connection,
                    background: WatchedBackgroundTime(),
                    makeSession: { recipient in
                        SessionSetup(recipient: recipient, bundleClient: keys.bundles, establisher: keys.sessions,
                                     tokens: tokens, backoff: Backoff(jitter: { 1 }))
                    }),
                clock: clock, now: now),
            receiver: receiver ?? FakeMessageReceiver(repository), sync: sync,
            confirmations: ConfirmationSender(
                store: confirmations, client: saved, tokens: tokens, deviceId: 1, clock: clock,
                backoff: Backoff(jitter: { 1 })),
            events: MessageEvents())
        messaging.events.observe(self) { [weak self] in self?.events.append($0) }
    }

    deinit { Task { @MainActor [messaging] in messaging.end() } }

    /// The transport of the attempt with this number, from 0.
    func transport(_ number: Int) -> ScriptedTransport { line.used[number] }

    var transports: [ScriptedTransport] { line.used }

    // MARK: - The app

    /// Brings the app to the front and returns once it is connected.
    func open() async {
        messaging.enterForeground()
        await waitUntilOpen()
    }

    func waitUntilOpen() async {
        await wait { self.connection.state == .open }
        await line.used.last?.reads.wait(for: 1)
    }

    /// Fetches missed messages, by connecting the first time, and returns once they have been handled.
    func fetch() async {
        if connection.state == .open { return await messaging.refresh() }
        await open()
        await sync.run?.value
    }

    /// A chat as SwiftUI makes it, not on the screen yet.
    func makeChat(with sub: String = "bob", repository: (any MessageRepository)? = nil,
                  keyChangeLog: any KeyChangeReading = NoKeyChanges()) -> ChatThreadViewModel {
        ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: sub, deviceId: 1), repository: repository ?? self.repository,
            mySub: "alice", keyChangeLog: keyChangeLog, messaging: messaging, unopened: unopened, clock: clock,
            isAppInFront: { self.isAppInFront() })
    }

    /// One that is on the screen, with room for its notice.
    func openChat(with sub: String = "bob") -> ChatThreadViewModel {
        let chat = makeChat(with: sub)
        chat.open()
        chat.screenChanged(isInFront: true)
        chat.unopenedNoticeChanged(isVisible: true)
        return chat
    }

    /// The list as SwiftUI makes it, not on the screen yet.
    func makeList(repository: (any MessageRepository)? = nil, unopened: (any UnopenedMessageStore)? = nil,
                  expiry: (any ExpiryStore)? = nil) -> ConversationListViewModel {
        ConversationListViewModel(
            repository: repository ?? self.repository, messaging: messaging, unopened: unopened ?? self.unopened,
            expiry: expiry ?? self.expiry, clock: clock, isAppInFront: { self.isAppInFront() }, now: now)
    }

    /// One that is on the screen, with room for its notices.
    func openList(repository: (any MessageRepository)? = nil, unopened: (any UnopenedMessageStore)? = nil,
                  expiry: (any ExpiryStore)? = nil) -> ConversationListViewModel {
        let list = makeList(repository: repository, unopened: unopened, expiry: expiry)
        list.open()
        list.screenChanged(isInFront: true)
        list.unopenedNoticeChanged(isVisible: true)
        list.expiryNoticeChanged(isVisible: true)
        return list
    }

    /// The real screen, which reaches nobody. Its chats open too.
    func makeListView(signedInAgain: Int = 0, announce: @escaping @MainActor (String) -> Void = { _ in },
                      signOut: @escaping () async throws -> Void = {}) -> ConversationListView {
        ConversationListView(
            lookup: FixedLookup(result: .failure(.notFound)), messaging: messaging, keyChangeLog: NoKeyChanges(),
            repository: repository, mySub: "alice", unopened: unopened, expiry: expiry, tokens: tokens,
            signedInAgain: signedInAgain, isAppInFront: { self.isAppInFront() }, announce: announce, clock: clock,
            now: now, signOut: signOut)
    }

    @discardableResult
    func add(_ text: String, to sub: String = "bob") throws -> String {
        try queue.add(text, to: ResolvedRecipient(sub: sub, deviceId: 1)).messageId
    }

    // MARK: - The server

    /// Delivers a message over the latest connection and returns once the app has handled it.
    func deliver(_ envelope: MessageEnvelope) async {
        guard let transport = line.used.last else { return }
        // The frame before may still be being handled.
        await transport.reads.wait(for: transport.framesGiven.count + 1)
        let reads = transport.reads.count
        transport.deliver(envelope)
        await transport.reads.wait(for: reads + 1)
    }

    func deliver(_ text: String, id: String? = nil, at seconds: TimeInterval = 0, from sub: String = "bob")
        async throws {
        await deliver(try .readable(text, id: id ?? text, at: seconds, from: sub))
    }

    /// Records messages that cannot be opened and tells the screens, as happens when they arrive.
    func receiveUnopenable(_ ids: String..., from sub: String = "bob") throws {
        try database.write { conn in
            for id in ids {
                _ = try UnopenedRows.note(UnopenedMessage(messageId: id, peerSub: sub), at: now(), in: conn)
            }
        }
        messaging.events.post(.unopened(peerSub: sub))
    }

    // MARK: - Waiting and looking

    func untoldIds() throws -> [String] { try unopened.untold(from: nil).map(\.messageId) }

    /// Returns once `condition` is true, or the test's time is over.
    func wait(until condition: () -> Bool) async {
        while !condition(), !Task.isCancelled { await Task.yield() }
    }

    /// Moves the time on in steps until `condition` is true.
    func pass(until condition: () -> Bool) async {
        while !condition(), !Task.isCancelled {
            clock.advance(by: .milliseconds(100))
            for _ in 0..<20 { await Task.yield() }
        }
    }

    /// Moves the time on at once, after everybody has begun to wait and until everything due has happened.
    func pass(_ duration: Duration) async {
        for _ in 0..<20 { await Task.yield() }
        clock.advance(by: duration)
        for _ in 0..<20 { await Task.yield() }
    }

    /// Moves the time on by a minute, letting everything due happen.
    func passAMinute() async {
        for _ in 0..<60 {
            clock.advance(by: .seconds(1))
            for _ in 0..<20 { await Task.yield() }
        }
    }

    func stored(with sub: String = "bob") throws -> [StoredMessage] {
        try store.stored.loadThread(conversationId: ConversationKey.of(["alice", sub]))
    }

    /// Of the messages with Bob, by their text: those written at the same moment have no fixed order.
    func statuses() throws -> [String: MessageStatus] {
        Dictionary(uniqueKeysWithValues: try stored().map { ($0.body, $0.status) })
    }

    func save(_ text: String, at seconds: TimeInterval, with sub: String = "bob", isMine: Bool = false,
              status: MessageStatus = .sent) throws {
        try store.stored.save(StoredMessage(
            messageId: text, conversationId: ConversationKey.of(["alice", sub]), peerSub: sub, isMine: isMine,
            sentAt: Date(timeIntervalSince1970: seconds), body: text, status: status))
    }
}

extension MessageEnvelope {
    /// A delivered message to Alice whose content ``FakeMessageReceiver`` can read.
    static func readable(
        _ text: String, id: String, at seconds: TimeInterval = 0, from sub: String? = "bob",
        conversationId: String = "c"
    ) throws -> MessageEnvelope {
        let content = MessageContent(sentAt: Date(timeIntervalSince1970: seconds), text: text)
        return MessageEnvelope(
            messageId: id, toSub: "alice", toDeviceId: 1, fromDeviceId: 1, messageType: .normal,
            conversationId: conversationId, ciphertext: try content.serialized().base64EncodedString(), fromSub: sub)
    }

    /// Delivers what `ReceivingPhone`'s Bob wrote.
    init(_ message: ReceivedMessage) {
        self.init(
            messageId: message.messageId, toSub: "alice", toDeviceId: 1, fromDeviceId: message.senderDeviceId,
            messageType: message.type, conversationId: "c", ciphertext: message.ciphertext, fromSub: message.senderSub)
    }
}

extension BacklogMessage {
    /// One from Bob whose content ``FakeMessageReceiver`` can read.
    static func readable(_ text: String, id: String, at seconds: TimeInterval = 0) throws -> BacklogMessage {
        let envelope = try MessageEnvelope.readable(text, id: id, at: seconds)
        return BacklogMessage(ReceivedMessage(envelope, from: "bob"))
    }

    init(_ message: ReceivedMessage) {
        self.init(
            messageId: message.messageId, fromSub: message.senderSub, fromDeviceId: message.senderDeviceId,
            toDeviceId: 1, messageType: message.type, conversationId: "c", ciphertext: message.ciphertext,
            cursor: message.messageId)
    }
}

/// The server's backlog, which holds what the test puts there until it is served.
@MainActor
final class ServedBacklog: MessageHistoryClient {
    let fetches = EventCount()
    var messages: [BacklogMessage] = []

    func fetchHistory(cursor: String?, limit: Int, accessToken: String) async throws -> BacklogPage {
        defer {
            messages = []
            fetches.record()
        }
        return BacklogPage(messages: messages, hasMore: false)
    }

    /// A real sync of it.
    func sync(to receiver: any MessageReceiving, in database: DatabaseQueue,
              tokens: any AccessTokens = FakeAccessTokens()) throws -> BacklogSync {
        BacklogSync(
            client: self, receiver: receiver, cursor: try GRDBBacklogCursor(database: database),
            confirmations: FakeHistoryConfirmations(), expiry: FakeExpiryStore(), tokens: tokens)
    }
}

/// Each sign-in has its own token, `first` and then `again`. The first one's is refused once it has ended, as is its
/// renewal.
@MainActor
final class EndingSignIn: AccessTokens {
    private var token = "first"

    func token() async throws -> String { token }

    func token(replacing refused: String) async throws -> String {
        guard refused != token else { throw RenewalError.rejected }
        return token
    }

    func signInAgain() { token = "again" }
}
