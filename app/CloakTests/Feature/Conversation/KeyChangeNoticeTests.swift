import Foundation
import GRDB
import os
import Testing
@testable import Cloak

/// The notice that a chat shows when the contact's keys change. Real libsignal stores for Alice, whose chat it is, and
/// for Bob, who reinstalls.
@Suite(.timeLimit(.minutes(1))) @MainActor struct KeyChangeNoticeTests {
    private static let day: TimeInterval = 86_400

    @Test("spec:messaging/notice-names-the-likely-causes")
    func notice_saysWhatHappened() {
        #expect(String(localized: ChatTimeline.keyChangeNotice) == """
            This person's security keys changed. They may have a new iPhone, have reinstalled Cloak or have signed out \
            and back in. Messages they hadn't received won't arrive.
            """)
    }

    enum SendingPath: CaseIterable { case refused, sessionMissing }

    @Test("spec:messaging/change-found-when-sending-shows-the-notice", arguments: SendingPath.allCases)
    func changeFoundWhenSending_showsTheNotice(path: SendingPath) async throws {
        let chat = try NoticeChat()
        await chat.open()
        chat.server.contact = try Install("bob")
        if path == .sessionMissing { try chat.alice.forgetSessions() }
        // Withholds "accepted" only.
        chat.transport.answerTo = { [server = chat.server] in
            server.receive($0) == .accepted ? nil : .recipientKeysChanged
        }

        let send = Task { [model = chat.model] in await model.send("hello") }
        await chat.transport.writes.wait(for: path == .refused ? 2 : 1)
        await settle()

        #expect(chat.model.bubbles.map(\.status) == [.sending])
        #expect(chat.notices == 1)

        chat.transport.answer(try #require(chat.model.bubbles.first).id, .accepted)
        await send.value
        #expect(chat.model.bubbles.map(\.status) == [.sent])
        #expect(chat.notices == 1)
    }

    enum ReceivingPath: CaseIterable { case openChat, backlogSync }

    @Test("spec:messaging/change-found-when-receiving-shows-the-notice", arguments: ReceivingPath.allCases)
    func changeFoundWhenReceiving_showsTheNotice(path: ReceivingPath) async throws {
        let chat = try NoticeChat()
        await chat.open()
        let message = try chat.reinstalledBobWrites("new phone", secondsAfterTheNotice: -60).message

        switch path {
        case .openChat: await chat.deliver(message)
        case .backlogSync: try await chat.syncBacklog(message)
        }

        #expect(chat.rows == ["day Today", "new phone", "notice"])
        #expect(chat.model.error == nil)
    }

    /// The new key is stored although the message itself says nothing readable.
    @Test func changeFoundByAMessageWithoutReadableContent_showsTheNotice() async throws {
        let chat = try NoticeChat()
        await chat.open()
        let bob = try Install("bob")
        try bob.establisher.establishOutbound(with: chat.alice.bundle(oneTimePreKey: 1), recipientSub: "alice")

        await chat.deliver(try bob.encrypt("not message content", to: "alice"))

        #expect(chat.rows == ["day Today", "notice"])
        #expect(chat.model.error != nil)
    }

    /// libsignal stores the new key before the session, so storing the session can still fail.
    @Test func changeFoundByAMessageThatCannotBeOpened_showsTheNotice() async throws {
        let failing = ChangeThenFailure()
        let model = ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), myDeviceId: 1, repository: try WatchedRepository(),
            mySub: "alice", bundleClient: UnreachableBundleClient(), establisher: FixedSessions(exists: true),
            crypto: failing, keyChangeLog: failing, transport: ScriptedTransport(), tokens: FakeAccessTokens())

        await model.receive(MessageEnvelope(
            messageId: "m1", toSub: "alice", toDeviceId: 1, fromDeviceId: 1, messageType: .preKey,
            conversationId: "c", ciphertext: "AQID", fromSub: "bob"))

        #expect(NoticeChat.rows(of: model) == ["day Today", "notice"])
        #expect(model.error == "A message couldn't be opened on this device and was skipped.")
    }

    @Test("spec:messaging/notice-survives-a-relaunch")
    func reopenedDatabase_keepsTheNoticeInItsPlace() throws {
        let (alice, _) = try Install.chattingPair(now: NoticeChat.noticedAt)
        try alice.establisher.replaceSession(with: Install("bob").bundle(), recipientSub: "bob")
        let messages = try GRDBMessageRepository(database: alice.database)
        for (text, offset) in [("before", -Self.day), ("after", 60)] {
            try messages.save(StoredMessage(
                messageId: text, conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob", isMine: false,
                sentAt: NoticeChat.noticedAt.addingTimeInterval(offset), body: text, status: .sent))
        }
        let path = alice.database.path
        try alice.database.close()

        let reopened = try EncryptedDatabase.open(path: path, passphrase: "k")
        let model = ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), myDeviceId: 1,
            repository: try GRDBMessageRepository(database: reopened), mySub: "alice",
            bundleClient: UnreachableBundleClient(), establisher: FixedSessions(exists: true), crypto: ReadableCrypto(),
            keyChangeLog: try SignalKeyStore(database: reopened, identity: .generate(), registrationId: 1),
            transport: ScriptedTransport(), tokens: FakeAccessTokens())
        model.loadHistory()

        #expect(NoticeChat.rows(of: model) == ["day Yesterday", "before", "day Today", "notice", "after"])
    }

    enum FirstContact: CaseIterable { case sending, receiving }

    @Test("spec:messaging/first-keys-show-no-notice", arguments: FirstContact.allCases)
    func firstKeys_showNoNotice(contact: FirstContact) async throws {
        let chat = try NoticeChat(haveChatted: false)
        await chat.open()

        switch contact {
        case .sending:
            await chat.model.send("hello")
        case .receiving:
            await chat.deliver(try chat.write("hello", from: chat.server.contact, oneTimePreKey: 0))
        }

        chat.model.loadHistory()  // reads the changes, as opening the chat again does

        #expect(try chat.alice.storedKey(of: "bob") == chat.server.contact.identityKey)
        #expect(chat.model.bubbles.map(\.text) == ["hello"])
        #expect(chat.model.bubbles.map(\.status) == [.sent])
        #expect(chat.notices == 0)
    }

    /// The late message brings the earlier key back, so the next send finds the new one again.
    @Test("spec:messaging/one-change-shows-one-notice")
    func lateMessageWithTheOldKey_showsNoFurtherNotice() async throws {
        let chat = try NoticeChat()
        await chat.open()
        let oldBob = chat.server.contact
        let late = try chat.write("late", from: oldBob, secondsAfterTheNotice: -120)
        let (bob, message) = try chat.reinstalledBobWrites("new phone", secondsAfterTheNotice: -60)
        await chat.deliver(message)
        #expect(chat.rows == ["day Today", "new phone", "notice"])

        await chat.deliver(late)
        #expect(try chat.alice.storedKey(of: "bob") == oldBob.identityKey)
        #expect(chat.rows == ["day Today", "late", "new phone", "notice"])

        await chat.model.send("welcome back")
        #expect(try chat.alice.storedKey(of: "bob") == bob.identityKey)
        #expect(chat.model.bubbles.last?.status == .sent)
        #expect(chat.notices == 1)
    }
}

/// Records a key change with each message, then fails to open it.
private final class ChangeThenFailure: MessageCrypting, KeyChangeReading {
    private struct StoreFailure: Error {}
    private let recorded = OSAllocatedUnfairLock(initialState: [KeyChange]())

    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        throw StoreFailure()
    }

    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32) throws
        -> Data {
        let change = KeyChange(id: "change", peerSub: senderSub, noticedAt: NoticeChat.noticedAt)
        recorded.withLock { $0.append(change) }
        throw StoreFailure()
    }

    func changes(peerSub: String) throws -> [KeyChange] { recorded.withLock { $0 } }
}

/// Alice's open chat with Bob, as the chat screen lays it out on the day she notices his new keys.
@MainActor
private final class NoticeChat {
    /// 24 Dec 2025, 18:13 UTC.
    nonisolated static let noticedAt = Date(timeIntervalSince1970: 1_766_600_000)

    let alice: Install
    let server: ContactServer
    let transport = ScriptedTransport(receipt: nil)
    let model: ChatThreadViewModel
    private let repository: WatchedRepository
    private var visit: Task<Void, Never>?

    init(haveChatted: Bool = true) throws {
        let bob: Install
        if haveChatted {
            (alice, bob) = try Install.chattingPair(now: Self.noticedAt)
        } else {
            (alice, bob) = (try Install("alice", now: Self.noticedAt), try Install("bob"))
        }
        server = ContactServer(contact: bob)
        repository = try WatchedRepository()
        transport.answerTo = { [server] in server.receive($0) }
        model = ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), myDeviceId: 1, repository: repository,
            mySub: "alice", bundleClient: server, establisher: alice.establisher, crypto: alice.crypto,
            keyChangeLog: alice.store, transport: transport, tokens: FakeAccessTokens())
    }

    var rows: [String] { Self.rows(of: model) }
    var notices: Int { rows.filter { $0 == "notice" }.count }

    static func rows(of model: ChatThreadViewModel) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = Locale(identifier: "en_GB")
        return ChatTimeline.items(
            for: model.bubbles, keyChanges: model.keyChanges,
            formatter: MessageDateFormatter(calendar: calendar, now: { noticedAt })
        ).map {
            switch $0 {
            case .dayHeader(_, let label): "day \(label)"
            case .keyChange: "notice"
            case .message(let bubble, _, _): bubble.text
            }
        }
    }

    func open() async {
        visit = await model.open(over: transport)
        await transport.reads.wait(for: 1)
    }

    func write(
        _ text: String, from bob: Install, secondsAfterTheNotice seconds: TimeInterval = 0, oneTimePreKey: Int? = nil
    ) throws -> EncryptedPayload {
        if let oneTimePreKey {
            try bob.establisher.establishOutbound(
                with: alice.bundle(oneTimePreKey: oneTimePreKey), recipientSub: "alice")
        }
        let content = MessageContent(sentAt: Self.noticedAt.addingTimeInterval(seconds), text: text)
        return try bob.crypto.encrypt(try content.serialized(), to: "alice", deviceId: 1)
    }

    func reinstalledBobWrites(
        _ text: String, secondsAfterTheNotice seconds: TimeInterval
    ) throws -> (bob: Install, message: EncryptedPayload) {
        let bob = try Install("bob")
        server.contact = bob
        return (bob, try write(text, from: bob, secondsAfterTheNotice: seconds, oneTimePreKey: 1))
    }

    /// Returns when the chat has handled the message.
    func deliver(_ payload: EncryptedPayload) async {
        let reads = transport.reads.count
        transport.deliver(MessageEnvelope(
            messageId: UUID().uuidString.lowercased(), toSub: "alice", toDeviceId: 1, fromDeviceId: 1,
            messageType: payload.type, conversationId: "c", ciphertext: payload.ciphertext.base64EncodedString(),
            fromSub: "bob"))
        await transport.reads.wait(for: reads + 1)
    }

    /// The list syncs while the chat covers it, then the chat reads its history, as the screens do.
    func syncBacklog(_ payload: EncryptedPayload) async throws {
        let served = BacklogMessage(
            messageId: "m1", fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: payload.type,
            conversationId: "c", ciphertext: payload.ciphertext.base64EncodedString(), cursor: "1")
        let list = ConversationListViewModel(repository: repository, backlogSync: BacklogSync(
            client: FakeMessageHistoryClient(pages: [BacklogPage(messages: [served], hasMore: false)]),
            crypto: alice.crypto, repository: repository, cursor: try GRDBBacklogCursor(database: alice.database),
            mySub: "alice", tokens: FakeAccessTokens()))
        await list.refresh()
        #expect(list.syncCount == 1)
        model.loadHistory()
    }
}
