import Foundation
import Testing
@testable import Cloak

/// The chat over real Signal sessions, for Alice and for Bob, whose server hands out his keys.
@Suite(.timeLimit(.minutes(1))) @MainActor struct ChatThreadViewModelTests {
    private let alice: Install
    private let bob: Install
    private let server: ContactServer
    private let test: MessagingScenario
    private let chat: ChatThreadViewModel

    /// They have never written to each other.
    init() throws {
        (alice, bob) = (try Install("alice"), try Install("bob"))
        let server = ContactServer(contact: bob)
        self.server = server
        test = try MessagingScenario(
            [ScriptedTransport()], database: alice.database,
            keys: .init(crypto: alice.crypto, bundles: server, sessions: alice.establisher),
            receiver: MessageReceiver(crypto: alice.crypto, mySub: "alice"))
        chat = test.openChat()
    }

    private func waitUntilSent(_ count: Int) async {
        await test.wait { chat.bubbles.map(\.state) == Array(repeating: .sent, count: count) }
    }

    // MARK: - Sending

    @Test func firstMessage_isAPreKeyMessage_withItsAddress() async throws {
        await test.open()

        chat.send("hi")
        await waitUntilSent(1)

        #expect(server.fetches.count == 1)
        #expect(chat.error == nil)
        let bubble = try #require(chat.bubbles.first)
        #expect(bubble.text == "hi")
        #expect(bubble.isMine)
        let envelope = try #require(test.transport(0).sent.first)
        #expect(envelope.messageId == bubble.id)
        #expect(envelope.messageType == .preKey)
        #expect(envelope.toSub == "bob")
        #expect(envelope.toDeviceId == 1)
        #expect(envelope.fromDeviceId == 1)
        #expect(envelope.toIdentityKey == bob.identityKey.base64EncodedString())
        // The server drops any other.
        #expect(envelope.conversationId == ConversationKey.of(["alice", "bob"]))
    }

    @Test func secondMessage_fetchesNoKeys() async throws {
        await test.open()

        chat.send("hi")
        await waitUntilSent(1)
        chat.send("again")
        await waitUntilSent(2)

        #expect(server.fetches.count == 1)
        #expect(chat.bubbles.map(\.text) == ["hi", "again"])
        #expect(test.transport(0).sent.count == 2)
    }

    /// Two set-ups would use up another of Bob's one-time prekeys.
    @Test("spec:messaging/concurrent-first-sends-fetch-once")
    func firstMessagesAtOnce_fetchKeysOnce() async throws {
        await test.open()

        chat.send("hi")
        chat.send("yo")
        await waitUntilSent(2)

        #expect(server.fetches.count == 1)
        #expect(test.transport(0).sent.count == 2)
    }

    @Test("spec:messaging/existing-session-is-reused")
    func sessionFromAnEarlierVisit_isUsed() async throws {
        try alice.establisher.establishOutbound(with: bob.bundle(), recipientSub: "bob")
        await test.open()

        chat.send("again")
        await waitUntilSent(1)

        #expect(server.fetches.isEmpty)
    }

    // MARK: - Receiving

    @Test func messagesFromBob_areShownInOrder() async throws {
        try bob.establisher.establishOutbound(with: alice.bundle(), recipientSub: "alice")
        await test.open()

        for (index, text) in ["msg1", "msg2"].enumerated() {
            let content = MessageContent(sentAt: Date(timeIntervalSince1970: Double(100 * (index + 1))), text: text)
            let payload = try bob.crypto.encrypt(try content.serialized(), to: "alice", deviceId: 1)
            await test.deliver(MessageEnvelope(ReceivedMessage(payload, id: "s-\(index)")))
        }

        #expect(chat.bubbles.map(\.text) == ["msg1", "msg2"])
        #expect(chat.bubbles.map(\.id) == ["s-0", "s-1"])
        #expect(chat.bubbles.allSatisfy { !$0.isMine })
        #expect(chat.error == nil)
    }

    @Test("spec:messaging/decrypt-failure-surfaces-an-error")
    func messageThatCannotBeOpened_showsAnError_andNoBubble() async throws {
        await test.open()

        // Valid base64, but no Signal message.
        await test.deliver(MessageEnvelope(ReceivedMessage(
            messageId: "garbage", senderSub: "bob", senderDeviceId: 1, type: .preKey,
            ciphertext: Data("notavalidciphertextXXXXXXXXXXXXXXXXX".utf8).base64EncodedString())))

        #expect(chat.bubbles.isEmpty)
        #expect(chat.unopenedNotice == "A message couldn't be opened on this device and was skipped.")
    }
}
