import Foundation
import OSLog

/// One contact's connection: connects, reads, and encrypts and sends messages. A message is sent once the server's
/// receipt says that it was accepted. The connection outlives the chat screen: when the user leaves, the messages
/// already handed to ``send(_:messageId:)`` get their result first, and then it closes. A message refused because of
/// the contact's keys is sent again by ``KeyChangeRecovery``, and stays unfinished until then.
///
/// It connects once. After it has ended, the next opening of the chat gets a new one from ``ChatConnections``.
@MainActor
final class ChatConnection {
    /// What every connection of one signed-in user shares.
    struct Services {
        let mySub: String
        let myDeviceId: UInt32
        let repository: any MessageRepository
        let bundleClient: any PreKeyBundleClient
        let establisher: any SessionEstablishing
        let crypto: any MessageCrypting
        let tokens: any AccessTokens
        let background: any BackgroundTime
    }

    private enum Phase { case idle, connecting, open, ended }

    /// An open chat, waiting in ``run()`` until the connection ends or the user leaves.
    private struct Visit {
        let number: Int
        let end: CheckedContinuation<Void, any Error>
    }

    private static let log = Log.logger(category: "conversation")

    /// Status changes go to the open chat; they are also stored, before it is told.
    var onStatus: (@MainActor (String, MessageStatus) -> Void)?
    /// Inbound messages go to the open chat only.
    var onMessage: (@MainActor (MessageEnvelope) async -> Void)?
    /// Tells the open chat that sending replaced the contact's stored key, before the message is sent with the new one.
    var onKeysReplaced: (@MainActor () -> Void)?
    /// Tells the open chat that the connection failed, before it hears of the messages that fail with it.
    var onFailure: (@MainActor () -> Void)?
    var hasEnded: Bool { phase == .ended }

    private let recipient: ResolvedRecipient
    private let services: Services
    private let transport: any MessageTransport
    private let conversationId: String
    private let onEnd: () -> Void
    /// The messages handed over that have no result yet.
    private let unfinished = UnfinishedMessages()
    /// Holds messages back until the connection is open, and while refused ones are sent again.
    private let queue = SendQueue()
    private let session: SessionSetup
    private let receipts: ReceiptTracker
    private let recovery: KeyChangeRecovery

    private var phase = Phase.idle
    private var visit: Visit?
    private var visitCount = 0
    /// The user has left, so the connection ends once nothing is waiting.
    private var isLeft = false
    /// Connects and reads. Owned here, so it goes on when the view's task ends.
    private var reader: Task<Void, Never>?
    private var disconnecting: Task<Void, Never>?
    /// The user has signed in again since the attempt in progress began, so its failure may be the old sign-in's.
    private var connectsOnceMore = false

    private var holdsBackgroundTime = false

    /// - Parameters:
    ///   - receiptTimeout: how long the server may take to answer a message once it is written.
    ///   - onEnd: called once, when the connection has ended and all its messages have their result.
    init(
        recipient: ResolvedRecipient, services: Services, transport: any MessageTransport,
        receiptTimeout: Duration = .seconds(10), clock: any Clock<Duration>, onEnd: @escaping () -> Void
    ) {
        self.recipient = recipient
        self.services = services
        self.transport = transport
        self.onEnd = onEnd
        conversationId = ConversationKey.of([services.mySub, recipient.sub])
        session = SessionSetup(
            recipient: recipient, bundleClient: services.bundleClient, establisher: services.establisher,
            tokens: services.tokens)
        receipts = ReceiptTracker(timeout: receiptTimeout, clock: clock)
        recovery = KeyChangeRecovery(messages: unfinished, queue: queue, session: session)
        session.onReplaced = { [weak self] in self?.onKeysReplaced?() }
        receipts.onTimeout = { [weak self] in self?.receiptTimedOut($0) }
        recovery.sendAgain = { [weak self] in try await self?.write($0) }
        recovery.fail = { [weak self] in self?.settle($0, as: .failed) }
    }

    // MARK: - Opening and leaving the chat

    /// Connects, unless it already has, and returns when the connection ends, throwing its error. Cancelling the
    /// caller means that the user left, like ``leave()``: this throws `CancellationError` at once and messages still
    /// being sent go on. So does a newer call, which takes the connection over.
    func run() async throws {
        try Task.checkCancellation()
        guard phase != .ended else { throw WebSocketTransportError.notConnected }
        visitCount += 1
        let number = visitCount
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { end in
                visit?.end.resume(throwing: CancellationError())
                visit = Visit(number: number, end: end)
                isLeft = false
                if phase == .idle { connect() }
            }
        } onCancel: {
            Task { @MainActor in self.leave(visit: number) }
        }
    }

    /// Closes the connection once nothing is waiting.
    func leave() {
        guard let visit else { return }
        self.visit = nil
        isLeft = true
        visit.end.resume(throwing: CancellationError())
        if unfinished.isEmpty { end(with: .failure(CancellationError())) }
    }

    /// Leaves the chat and ends the connection without waiting: what is still unfinished is stored as failed before
    /// this returns. The open chat is not told of a failure.
    func close() {
        leave()
        end(with: .failure(CancellationError()))
    }

    /// Ignores a visit that is already over: a newer one may be using the connection.
    private func leave(visit number: Int) {
        if visit?.number == number { leave() }
    }

    /// Asks iOS for time until the last message has its result and, if the chat was left, the connection is closed.
    /// Asked for with the first message, not on leaving: the user can also leave the app with the chat still open.
    private func holdBackgroundTime() {
        guard !holdsBackgroundTime else { return }
        holdsBackgroundTime = true
        // Throws nothing: the work does not.
        Task { [background = services.background] in try await background.run { await self.waitUntilAllFinished() } }
    }

    private func waitUntilAllFinished() async {
        await unfinished.waitUntilEmpty()
        holdsBackgroundTime = false
        await disconnecting?.value
    }

    // MARK: - Connecting and reading

    private func connect() {
        phase = .connecting
        queue.hold()
        reader = Task {
            do {
                try await openConnection()
                try Task.checkCancellation()
                phase = .open
                queue.release()
                for try await frame in await transport.inbound() { await handle(frame) }
                end(with: .success(()))
            } catch {
                if !hasEnded {
                    Self.log.error("Connection failed \(Log.kind(of: error), privacy: .public)")
                }
                end(with: .failure(error))
            }
        }
    }

    /// Connects, retried once after a 401, and once more, within the same attempt, for each time the user signed in
    /// again while it failed.
    private func openConnection() async throws {
        while true {
            connectsOnceMore = false
            do {
                return try await services.tokens.authorized { [transport] in
                    try await transport.connect(accessToken: $0)
                }
            } catch where connectsOnceMore {
                try Task.checkCancellation()
                Self.log.notice("Connecting again after a new sign-in \(Log.kind(of: error), privacy: .public)")
            }
        }
    }

    /// The attempt in progress may be the ended sign-in's, so if it fails it is made again.
    func signedInAgain() {
        connectsOnceMore = phase == .connecting
    }

    private func handle(_ frame: InboundFrame) async {
        switch frame {
        case let .message(envelope):
            // Decrypting uses up the message's key, so with no chat open it is left for the next backlog sync.
            guard visit != nil, let onMessage else {
                Self.log.notice("Left for the next sync messageId=\(envelope.messageId, privacy: .public)")
                return
            }
            await onMessage(envelope)
        case let .receipt(receipt):
            handle(receipt)
        }
    }

    /// Only "accepted" can still change a message that has its result: the server has it, so it did not fail.
    private func handle(_ receipt: MessageReceipt) {
        let messageId = receipt.messageId
        guard !hasEnded, receipts.expects(messageId) else {
            Self.log.notice("Ignored a receipt messageId=\(messageId, privacy: .public)")
            return
        }
        switch receipt.outcome {
        case .accepted:
            receipts.accepted(messageId)
            if unfinished[messageId] != nil {
                settle(messageId, as: .sent)
            } else {
                report(.sent, for: messageId)
            }
        case .rejected:
            logRefusal(receipt, as: .error)
            settle(messageId, as: .failed)
        case .recipientKeysChanged:
            logRefusal(receipt, as: .default)  // notice: expected, and recovered from
            receipts.stopWaiting(for: messageId)
            recovery.refused(messageId)
        }
    }

    private func logRefusal(_ receipt: MessageReceipt, as level: OSLogType) {
        Self.log.log(
            level: level,
            """
            Message refused messageId=\(receipt.messageId, privacy: .public) \
            outcome=\(receipt.outcome.rawValue, privacy: .public)
            """)
    }

    private func receiptTimedOut(_ messageId: String) {
        Self.log.error("No receipt in time messageId=\(messageId, privacy: .public)")
        settle(messageId, as: .failed)
    }

    /// Ends the connection, once: later calls, such as the reader's after leaving, change nothing.
    ///
    /// Every unfinished message fails here, whatever it is waiting for, and before the chat can get a new connection:
    /// a chat opened from then on would not hear of the result.
    private func end(with result: Result<Void, any Error>) {
        guard phase != .ended else { return }
        phase = .ended
        reader?.cancel()
        session.end()
        if visit != nil, case .failure = result { onFailure?() }
        for messageId in unfinished.ids { settle(messageId, as: .failed) }
        recovery.end()
        queue.fail(with: WebSocketTransportError.notConnected)
        onEnd()
        visit?.end.resume(with: result)
        visit = nil
        disconnecting = Task { [transport] in await transport.disconnect() }
    }

    // MARK: - Sending

    /// Lazily ensures a PQXDH session, then encrypts and sends `content`. While connecting, all of that waits for the
    /// connection; once written, no message waits for another's receipt. Returns when the message has its result,
    /// which is stored and reported to ``onStatus``, at the latest when the connection ends.
    func send(_ content: MessageContent, messageId: String) async {
        unfinished.add(content, id: messageId)
        holdBackgroundTime()
        do {
            try await queue.run {
                if try await session.ensure() { unfinished.markFetchUsed(messageId) }
                // It may have failed with its connection meanwhile; encrypting it would only use up a key.
                guard let message = unfinished[messageId] else { throw WebSocketTransportError.notConnected }
                do {
                    try await write(message)
                } catch is IdentityKeyMismatchError {
                    // Still this message's turn, so those behind it wait for its recovery.
                    recovery.refused(messageId)
                }
            }
        } catch {
            // It may have its result already, for example when it failed with its connection.
            guard unfinished[messageId] != nil else { return }
            Self.log.error(
                "Send failed messageId=\(messageId, privacy: .public) \(Log.kind(of: error), privacy: .public)")
            settle(messageId, as: .failed)
        }
        await unfinished.waitForResult(of: messageId)
    }

    /// Encrypts the message, writes it and starts the wait for its receipt. If the receipt came first, how the write
    /// ends no longer matters: the message has its result, or is being sent again.
    private func write(_ message: UnfinishedMessages.Message) async throws {
        let payload = try services.crypto.encrypt(
            try message.content.serialized(), to: recipient.sub, deviceId: recipient.deviceId)
        let currentTry = unfinished.startTry(message.id, for: payload.recipientIdentityKey)
        receipts.willWrite(message.id)
        do {
            try await transport.send(envelope(for: message.id, carrying: payload))
        } catch where unfinished[message.id]?.progress != currentTry {
            Self.log.notice(
                "Answered before the write failed messageId=\(message.id, privacy: .public)")
        }
        guard unfinished[message.id]?.progress == currentTry else { return }
        // Nobody is left to read the receipt.
        guard !hasEnded else { throw WebSocketTransportError.notConnected }
        receipts.didWrite(message.id)
    }

    /// Gives an unfinished message its result, once.
    private func settle(_ messageId: String, as status: MessageStatus) {
        guard unfinished.remove(messageId) else { return }
        receipts.stopWaiting(for: messageId)
        report(status, for: messageId)
        unfinished.wakeWaiters(for: messageId)
        if isLeft, unfinished.isEmpty { end(with: .failure(CancellationError())) }
    }

    /// Records a send's outcome, then tells the open chat. A failed write is logged by message id and leaves
    /// the stored row as it was: the chat still shows the outcome, and a row left `sending` is failed at next launch.
    private func report(_ status: MessageStatus, for messageId: String) {
        do {
            try services.repository.updateStatus(messageId: messageId, status: status)
        } catch {
            Self.log.error(
                """
                Status write failed messageId=\(messageId, privacy: .public) \
                status=\(status.rawValue, privacy: .public) \(Log.kind(of: error), privacy: .public)
                """)
        }
        onStatus?(messageId, status)
    }
}

private extension ChatConnection {
    func envelope(for messageId: String, carrying payload: EncryptedPayload) -> MessageEnvelope {
        MessageEnvelope(
            messageId: messageId,
            toSub: recipient.sub,
            toDeviceId: recipient.deviceId,
            fromDeviceId: services.myDeviceId,
            messageType: payload.type,
            conversationId: conversationId,
            ciphertext: payload.ciphertext.base64EncodedString(),
            toIdentityKey: payload.recipientIdentityKey.base64EncodedString())
    }
}
