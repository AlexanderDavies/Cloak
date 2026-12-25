import Foundation
import Testing
@testable import Cloak

/// The text a screen shows for a failure is fixed per failure, never an error's own description: a GRDB error's
/// text carries its SQL and a lookup or transport error's text can carry a handle or a `sub`
/// (keel-ios:api-and-errors §14.2, app/CLAUDE.md "Privacy in the UI").
@Suite @MainActor struct ErrorTextTests {
    private func expectSafe(_ text: String?, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(text != nil, "The failure must still surface", sourceLocation: sourceLocation)
        let shown = text ?? ""
        #expect(!shown.contains(LeakyError.sql), sourceLocation: sourceLocation)
        #expect(!shown.contains(LeakyError.handle), sourceLocation: sourceLocation)
    }

    private func makeThread(
        repository: MessageRepository = LeakyRepository(failLoad: false),
        transport: MessageTransport = LeakyTransport(),
        crypto: MessageCrypting = PassthroughCrypto()
    ) -> ChatThreadViewModel {
        ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1),
            myDeviceId: 1,
            repository: repository,
            mySub: "alice",
            bundleClient: UnusedBundleClient(),
            establisher: ReadySessions(),
            crypto: crypto,
            transport: transport,
            tokens: FakeAccessTokens())
    }

    @Test func historyReadFailure_loadHistory_showsFixedText() {
        let model = makeThread(repository: LeakyRepository(failLoad: true))

        model.loadHistory()

        expectSafe(model.error)
    }

    @Test func streamFailure_start_showsFixedText() async {
        let model = makeThread(transport: LeakyTransport(failInbound: true))

        await model.start()

        expectSafe(model.error)
    }

    @Test func transportFailure_send_showsFixedText() async {
        let model = makeThread(transport: LeakyTransport(failSend: true))

        await model.send("hi")

        expectSafe(model.error)
    }

    @Test func decryptFailure_receive_showsFixedText() async {
        let model = makeThread(crypto: LeakyCrypto())
        let envelope = MessageEnvelope(
            messageId: "m1", toSub: "alice", toDeviceId: 1, fromDeviceId: 1, messageType: .normal,
            conversationId: "c", ciphertext: Data("x".utf8).base64EncodedString(), fromSub: "bob")

        await model.receive(envelope)

        expectSafe(model.error)
    }

    @Test func undecodableCiphertext_receive_showsFixedTextWithoutTheMessageId() async {
        let model = makeThread()
        let envelope = MessageEnvelope(
            messageId: "id-\(LeakyError.handle)", toSub: "alice", toDeviceId: 1, fromDeviceId: 1,
            messageType: .normal, conversationId: "c", ciphertext: "%%%", fromSub: "bob")

        await model.receive(envelope)

        expectSafe(model.error)
    }

    @Test func storeReadFailure_loadList_showsFixedText() {
        let model = ConversationListViewModel(repository: LeakyRepository(failLoad: true), backlogSync: DoneSync())

        model.load()

        expectSafe(model.error)
    }

    @Test func lookupFailure_resolve_showsFixedText() async {
        let model = StartConversationViewModel(lookup: LeakyLookup(), tokens: FakeAccessTokens())
        model.handle = LeakyError.handle

        await model.resolve()

        guard case .failed(let text) = model.state else {
            Issue.record("Expected .failed, got \(model.state)")
            return
        }
        expectSafe(text)
    }
}

// MARK: - Fakes

/// An error whose description carries what must never reach a screen: SQL and a handle.
private struct LeakyError: LocalizedError {
    static let sql = "SELECT body FROM message"
    static let handle = "bob@example.com"
    var errorDescription: String? { "SQLite error 1: no such table - while executing `\(Self.sql)` for \(Self.handle)" }
}

private struct LeakyRepository: MessageRepository {
    let failLoad: Bool

    func save(_ message: StoredMessage) throws {}
    func contains(messageId: String) throws -> Bool { false }
    func updateStatus(messageId: String, status: MessageStatus) throws {}
    func loadThread(conversationId: String) throws -> [StoredMessage] {
        if failLoad { throw LeakyError() }
        return []
    }
    func latestPerConversation() throws -> [StoredMessage] {
        if failLoad { throw LeakyError() }
        return []
    }
}

private struct LeakyTransport: MessageTransport {
    var failSend = false
    var failInbound = false

    func connect(accessToken: String) async throws {}
    func send(_ envelope: MessageEnvelope) async throws {
        if failSend { throw LeakyError() }
    }
    func inbound() async -> AsyncThrowingStream<InboundFrame, Error> {
        let fail = failInbound
        return AsyncThrowingStream { $0.finish(throwing: fail ? LeakyError() : nil) }
    }
    func disconnect() async {}
}

private struct PassthroughCrypto: MessageCrypting {
    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        EncryptedPayload(ciphertext: plaintext, type: .normal, recipientIdentityKey: Data())
    }
    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32) throws
        -> Data { ciphertext }
}

private struct LeakyCrypto: MessageCrypting {
    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        throw LeakyError()
    }
    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32) throws
        -> Data { throw LeakyError() }
}

private struct ReadySessions: SessionEstablishing {
    func establishOutbound(with bundle: RemotePreKeyBundle, recipientSub: String) throws {}
    func replaceSession(with bundle: RemotePreKeyBundle, recipientSub: String) throws {}
    func storedKey(recipientSub: String, deviceId: UInt32) throws -> Data? { nil }
    func hasSession(recipientSub: String, deviceId: UInt32) -> Bool { true }
}

private struct UnusedBundleClient: PreKeyBundleClient {
    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle { throw LeakyError() }
}

private struct DoneSync: BacklogSyncing {
    func sync() async -> BacklogSyncResult {
        BacklogSyncResult(outcome: .completed, explainsEarlierMessages: false)
    }
}

private struct LeakyLookup: UserLookupClient {
    func lookup(handle: String, accessToken: String) async throws -> ResolvedRecipient { throw LeakyError() }
}
