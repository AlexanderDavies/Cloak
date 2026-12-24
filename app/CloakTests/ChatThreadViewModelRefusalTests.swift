import Foundation
import Testing
@testable import Cloak

/// What the chat thread does when the server refuses its token. The suite itself is in
/// `ChatThreadViewModelTests.swift`; these are apart to keep that file within the length limit.
extension ChatThreadViewModelTests {
    @Test("spec:sign-in-session/refused-chat-connection-is-retried-once")
    func refusedConnection_renewsAndConnectsAgain() async throws {
        let frame = try inboundFrame(text: "hello")
        let transport = RefusingTransport(refusals: 1, frames: [frame])
        let model = makeModel(transport: transport)

        await model.start()

        #expect(await transport.connectTokens == ["access-old", "access-new"])
        #expect(await transport.subscriptions == 1)
        #expect(model.bubbles.map(\.text) == ["hello"])
        #expect(model.error == nil)
    }

    @Test func refusedConnectionTwice_showsTheConnectError() async {
        let transport = RefusingTransport(refusals: 2)
        let model = makeModel(transport: transport)

        await model.start()

        #expect(await transport.connectTokens == ["access-old", "access-new"])
        #expect(await transport.subscriptions == 0)
        #expect(model.error == "Couldn't connect for new messages. Reopen the conversation to retry.")
    }

    @Test func refusedKeyFetch_renewsAndSendsTheMessageOnce() async {
        let transport = ScriptedTransport()
        let bundles = RefusingBundleClient()
        let model = makeModel(transport: transport, bundleClient: bundles, hasSession: false)
        let visit = await model.open(over: transport)

        await model.send("hi")

        #expect(await bundles.tokens == ["access-old", "access-new"])
        #expect(transport.sent.count == 1)
        #expect(model.bubbles.map(\.status) == [.sent])
        #expect(model.error == nil)
        visit.cancel()
    }

    /// Only the connection and the key fetch are retried: a refused message is shown as failed, never sent again.
    @Test func refusedSend_isNotRetried() async {
        let transport = RefusingTransport(refusesSends: true)
        let model = makeModel(transport: transport)

        await model.send("hi")

        #expect(await transport.sent.count == 1)
        #expect(model.bubbles.map(\.status) == [.failed])
        #expect(model.error == "Your message couldn't be sent.")
    }

    private func makeModel(
        transport: any MessageTransport, bundleClient: PreKeyBundleClient = RefusingBundleClient(),
        hasSession: Bool = true
    ) -> ChatThreadViewModel {
        ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), myDeviceId: 1, repository: EmptyRepository(),
            mySub: "alice", bundleClient: bundleClient, establisher: FixedSessions(exists: hasSession),
            crypto: PlainCrypto(), transport: transport, tokens: FakeAccessTokens())
    }

    private func inboundFrame(text: String) throws -> MessageEnvelope {
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 100), text: text).serialized()
        return MessageEnvelope(
            messageId: "m1", toSub: "alice", toDeviceId: 1, fromDeviceId: 1, messageType: .normal,
            conversationId: "c", ciphertext: content.base64EncodedString(), fromSub: "bob")
    }
}

/// Refuses the first `refusals` connections with 401, then accepts and delivers `frames`. Records every send, and
/// refuses it when `refusesSends`.
private actor RefusingTransport: MessageTransport {
    private var refusals: Int
    private let frames: [MessageEnvelope]
    private let refusesSends: Bool
    private(set) var connectTokens: [String] = []
    private(set) var subscriptions = 0
    private(set) var sent: [MessageEnvelope] = []

    init(refusals: Int = 0, frames: [MessageEnvelope] = [], refusesSends: Bool = false) {
        self.refusals = refusals
        self.frames = frames
        self.refusesSends = refusesSends
    }

    func connect(accessToken: String) async throws {
        connectTokens.append(accessToken)
        guard refusals == 0 else {
            refusals -= 1
            throw HTTPStatusError(status: 401)
        }
    }

    func send(_ envelope: MessageEnvelope) async throws {
        sent.append(envelope)
        if refusesSends { throw HTTPStatusError(status: 401) }
    }

    func inbound() async -> AsyncThrowingStream<InboundFrame, Error> {
        subscriptions += 1
        return AsyncThrowingStream { [frames] continuation in
            for frame in frames { continuation.yield(.message(frame)) }
            continuation.finish()
        }
    }

    func disconnect() async {}
}

/// Refuses the first fetch with 401.
private actor RefusingBundleClient: PreKeyBundleClient {
    private(set) var tokens: [String] = []

    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle {
        tokens.append(accessToken)
        if tokens.count == 1 { throw HTTPStatusError(status: 401) }
        return RemotePreKeyBundle(
            registrationId: 1, deviceId: 1, identityKey: "",
            signedPreKey: .init(keyId: 1, publicKey: "", signature: ""),
            oneTimePreKey: nil,
            kyberPreKey: .init(keyId: 1, publicKey: "", signature: ""))
    }
}

private struct EmptyRepository: MessageRepository {
    func save(_ message: StoredMessage) throws {}
    func contains(messageId: String) throws -> Bool { false }
    func updateStatus(messageId: String, status: MessageStatus) throws {}
    func loadThread(conversationId: String) throws -> [StoredMessage] { [] }
    func latestPerConversation() throws -> [StoredMessage] { [] }
}

struct FixedSessions: SessionEstablishing {
    let exists: Bool
    func establishOutbound(with bundle: RemotePreKeyBundle, recipientSub: String) throws {}
    func replaceSession(with bundle: RemotePreKeyBundle, recipientSub: String) throws {}
    func storedKey(recipientSub: String, deviceId: UInt32) throws -> Data? { nil }
    func hasSession(recipientSub: String, deviceId: UInt32) -> Bool { exists }
}

private struct PlainCrypto: MessageCrypting {
    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        EncryptedPayload(ciphertext: plaintext, type: .normal, recipientIdentityKey: Data())
    }
    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32) throws
        -> Data { ciphertext }
}
