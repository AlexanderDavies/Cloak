import Foundation
import os
import Testing
@testable import Cloak

/// A message sent while the chat is still connecting waits for that attempt. The suite itself is in
/// `ChatThreadViewModelTests.swift`; these are apart to keep that file within the length limit.
extension ChatThreadViewModelTests {
    @Test(.timeLimit(.minutes(1)))
    func sendDuringRenewal_waitsForTheConnection_andIsSentOnce() async throws {
        let chat = ConnectingChat(holding: .token)
        let start = Task { await chat.model.start() }
        await chat.tokens.gate.waitUntilHeld()

        let send = await chat.beginSend("hi")
        #expect(chat.model.bubbles.map(\.status) == [.sending])
        #expect(try await chat.transport.sentTexts().isEmpty)

        await chat.tokens.gate.release()
        await send.value

        #expect(try await chat.transport.sentTexts() == ["hi"])
        #expect(chat.model.bubbles.map(\.status) == [.sent])
        #expect(chat.repository.statuses == [.sent])
        #expect(chat.model.error == nil)
        await chat.close(start)
    }

    @Test(.timeLimit(.minutes(1)))
    func sendBetweenRefusalAndRetry_waitsForTheRetry_andIsSentOnce() async throws {
        let chat = ConnectingChat(holding: .replacement, refusals: 1)
        let start = Task { await chat.model.start() }
        await chat.tokens.gate.waitUntilHeld()

        let send = await chat.beginSend("hi")
        #expect(chat.model.bubbles.map(\.status) == [.sending])

        await chat.tokens.gate.release()
        await send.value

        #expect(await chat.transport.connects == 2)
        #expect(try await chat.transport.sentTexts() == ["hi"])
        #expect(chat.model.bubbles.map(\.status) == [.sent])
        #expect(chat.model.error == nil)
        await chat.close(start)
    }

    @Test(.timeLimit(.minutes(1)))
    func failedConnection_failsTheWaitingMessage_andLaterOnesDoNotWait() async throws {
        let chat = ConnectingChat(holding: .replacement, refusals: 2)
        let start = Task { await chat.model.start() }
        await chat.tokens.gate.waitUntilHeld()
        let send = await chat.beginSend("hi")

        await chat.tokens.gate.release()
        await send.value
        await start.value

        // It never reached the transport, so its key was not spent either.
        #expect(await chat.transport.sendCalls == 0)
        #expect(chat.crypto.encrypted.isEmpty)
        #expect(chat.model.bubbles.map(\.status) == [.failed])
        #expect(chat.repository.statuses == [.failed])
        #expect(chat.model.error == "Couldn't connect for new messages. Reopen the conversation to retry.")

        await chat.model.send("later")
        #expect(await chat.transport.sendCalls == 1)
        #expect(chat.model.bubbles.map(\.status) == [.failed, .failed])
        #expect(chat.model.error == "Couldn't connect for new messages. Reopen the conversation to retry.")
    }

    /// The user has left before the connection opened: the message still goes out once it does.
    @Test(.timeLimit(.minutes(1)))
    func chatClosedWhileConnecting_stillSendsTheWaitingMessage() async throws {
        let chat = ConnectingChat(holding: .token)
        let start = Task { await chat.model.start() }
        await chat.tokens.gate.waitUntilHeld()
        let send = await chat.beginSend("hi")

        start.cancel()
        await start.value
        #expect(chat.model.bubbles.map(\.status) == [.sending])

        await chat.tokens.gate.release()
        await send.value

        #expect(try await chat.transport.sentTexts() == ["hi"])
        #expect(chat.model.bubbles.map(\.status) == [.sent])
        #expect(chat.repository.statuses == [.sent])
        #expect(chat.model.error == nil)
    }

    /// To a new contact, so each message also needs the session the first one sets up. The third is sent once
    /// connected, while the first two are still going out, and must not overtake them.
    @Test(.timeLimit(.minutes(1)))
    func messagesSentWhileConnecting_areEncryptedAndSentInOrder() async throws {
        let chat = ConnectingChat(holding: .token, hasSession: false)
        let start = Task { await chat.model.start() }
        await chat.tokens.gate.waitUntilHeld()
        var sends = [await chat.beginSend("one"), await chat.beginSend("two")]

        await chat.tokens.gate.release()
        await chat.bundles.gate.waitUntilHeld()
        sends.append(await chat.beginSend("three"))
        await chat.bundles.gate.release()
        for send in sends { await send.value }

        #expect(chat.crypto.encrypted == ["one", "two", "three"])
        #expect(try await chat.transport.sentTexts() == ["one", "two", "three"])
        #expect(chat.model.bubbles.map(\.status) == [.sent, .sent, .sent])
        await chat.close(start)
    }

    @Test(.timeLimit(.minutes(1)))
    func waitingMessageFails_theOnesBehindItStillGoOutInOrder() async throws {
        let chat = ConnectingChat(holding: .token, unencryptable: "one")
        let start = Task { await chat.model.start() }
        await chat.tokens.gate.waitUntilHeld()
        let sends = [await chat.beginSend("one"), await chat.beginSend("two"), await chat.beginSend("three")]

        await chat.tokens.gate.release()
        for send in sends { await send.value }

        #expect(try await chat.transport.sentTexts() == ["two", "three"])
        #expect(chat.model.bubbles.map(\.status) == [.failed, .sent, .sent])
        #expect(chat.repository.statuses == [.failed, .sent, .sent])
        #expect(chat.model.error == "Your message couldn't be sent.")
        await chat.close(start)
    }
}

/// A chat thread whose connection attempt can be held part-way.
@MainActor
private struct ConnectingChat {
    let tokens: GatedAccessTokens
    let transport: SocketTransport
    let repository = StatusRepository()
    let crypto: RecordingCrypto
    let bundles = GatedBundleClient()
    let model: ChatThreadViewModel

    init(holding step: GatedAccessTokens.Step, refusals: Int = 0, hasSession: Bool = true,
         unencryptable: String? = nil) {
        crypto = RecordingCrypto(unencryptable: unencryptable)
        tokens = GatedAccessTokens(holding: step)
        transport = SocketTransport(refusals: refusals)
        model = ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), myDeviceId: 1, repository: repository,
            mySub: "alice", bundleClient: bundles, establisher: FixedSessions(exists: hasSession),
            crypto: crypto, transport: transport, tokens: tokens)
    }

    /// Starts a send and returns once it is waiting: it saves first and, on the main actor, runs on from there to its
    /// first suspension before this resumes.
    func beginSend(_ text: String) async -> Task<Void, Never> {
        var saves = repository.saves.makeAsyncIterator()
        let send = Task { await model.send(text) }
        _ = await saves.next()
        return send
    }

    func close(_ start: Task<Void, Never>) async {
        start.cancel()
        await start.value
    }
}

/// Holds its first caller until released; later callers pass.
private actor Gate {
    private var isOpen = false
    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?

    func pass() async {
        guard !isOpen, held == nil else { return }
        await withCheckedContinuation { continuation in
            held = continuation
            heldWaiter?.resume()
            heldWaiter = nil
        }
    }

    func waitUntilHeld() async {
        guard held == nil else { return }
        await withCheckedContinuation { heldWaiter = $0 }
    }

    func release() {
        isOpen = true
        held?.resume()
        held = nil
    }
}

private struct GatedAccessTokens: AccessTokens {
    /// The first token, as when it has expired, or the one asked for after a refusal.
    enum Step { case token, replacement }

    let gate = Gate()
    private let step: Step

    init(holding step: Step) { self.step = step }

    func token() async throws -> String {
        if step == .token { await gate.pass() }
        return "access-old"
    }

    func token(replacing refused: String) async throws -> String {
        if step == .replacement { await gate.pass() }
        return "access-new"
    }
}

/// Like the real transport: refuses `refusals` connections with 401, and throws from `send` until one is open. An
/// open connection stays open, and accepts every message.
private actor SocketTransport: MessageTransport {
    private var refusals: Int
    private var isOpen = false
    private var sent: [MessageEnvelope] = []
    private let frames: AsyncThrowingStream<InboundFrame, Error>
    private let received: AsyncThrowingStream<InboundFrame, Error>.Continuation
    private(set) var connects = 0
    private(set) var sendCalls = 0

    init(refusals: Int) {
        self.refusals = refusals
        (frames, received) = AsyncThrowingStream.makeStream()
    }

    func connect(accessToken: String) async throws {
        try Task.checkCancellation()
        connects += 1
        guard refusals == 0 else {
            refusals -= 1
            throw HTTPStatusError(status: 401)
        }
        isOpen = true
    }

    func send(_ envelope: MessageEnvelope) async throws {
        sendCalls += 1
        guard isOpen else { throw WebSocketTransportError.notConnected }
        sent.append(envelope)
        received.yield(.receipt(MessageReceipt(messageId: envelope.messageId, outcome: .accepted)))
    }

    func inbound() async -> AsyncThrowingStream<InboundFrame, Error> { frames }

    func disconnect() async {}

    func sentTexts() throws -> [String] {
        try sent.map { try MessageContent.deserialize(try #require(Data(base64Encoded: $0.ciphertext))).text }
    }
}

private struct GatedBundleClient: PreKeyBundleClient {
    let gate = Gate()

    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle {
        await gate.pass()
        return RemotePreKeyBundle(
            registrationId: 1, deviceId: 1, identityKey: "",
            signedPreKey: .init(keyId: 1, publicKey: "", signature: ""),
            oneTimePreKey: nil,
            kyberPreKey: .init(keyId: 1, publicKey: "", signature: ""))
    }
}

/// Signals each save, and records the statuses written after it.
private final class StatusRepository: MessageRepository {
    let saves: AsyncStream<Void>
    private let saved: AsyncStream<Void>.Continuation
    private let written = OSAllocatedUnfairLock(initialState: [MessageStatus]())

    init() { (saves, saved) = AsyncStream.makeStream() }

    var statuses: [MessageStatus] { written.withLock { $0 } }

    func save(_ message: StoredMessage) throws { saved.yield() }
    func contains(messageId: String) throws -> Bool { false }
    func updateStatus(messageId: String, status: MessageStatus) throws { written.withLock { $0.append(status) } }
    func loadThread(conversationId: String) throws -> [StoredMessage] { [] }
    func latestPerConversation() throws -> [StoredMessage] { [] }
}

/// Leaves the text readable and records it in the order it was encrypted. Refuses to encrypt `unencryptable`.
private final class RecordingCrypto: MessageCrypting {
    struct Refused: Error {}

    private let unencryptable: String?
    private let texts = OSAllocatedUnfairLock(initialState: [String]())

    init(unencryptable: String?) { self.unencryptable = unencryptable }

    var encrypted: [String] { texts.withLock { $0 } }

    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        let text = try MessageContent.deserialize(plaintext).text
        guard text != unencryptable else { throw Refused() }
        texts.withLock { $0.append(text) }
        return EncryptedPayload(ciphertext: plaintext, type: .normal, recipientIdentityKey: Data())
    }
    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32) throws
        -> Data { ciphertext }
}
