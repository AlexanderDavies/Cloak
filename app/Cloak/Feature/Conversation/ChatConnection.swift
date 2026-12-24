import Foundation
import OSLog

/// One contact's connection: connects, reads, and encrypts and sends messages. It outlives the chat screen: when the
/// user leaves, the messages already handed to ``send(_:messageId:)`` finish first, and then it closes.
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
    /// Called once, when the connection has ended.
    var onEnd: (() -> Void)?
    var hasEnded: Bool { phase == .ended }

    private let recipient: ResolvedRecipient
    private let services: Services
    private let transport: any MessageTransport
    private let conversationId: String
    /// Holds messages back until the connection is open.
    private let queue = SendQueue()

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

    /// How many messages have been handed over and have no result yet.
    private var unfinishedSends = 0
    /// The background time held after leaving, waiting for the last of them.
    private var allSent: CheckedContinuation<Void, Never>?
    private var holdsBackgroundTime = false

    /// Whether a PQXDH session is already established with `recipient`.
    private var sessionEstablished = false
    /// In-flight session establishment, memoized so concurrent sends share one establishment
    /// (rather than each fetching a bundle + re-running X3DH, consuming extra one-time prekeys).
    private var establishTask: Task<Void, Error>?

    init(recipient: ResolvedRecipient, services: Services, transport: any MessageTransport) {
        self.recipient = recipient
        self.services = services
        self.transport = transport
        conversationId = ConversationKey.of([services.mySub, recipient.sub])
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
        // The chat hears of the end before the messages held back fail, as nothing suspends in between: the error it
        // goes on showing is theirs.
        defer { if hasEnded { queue.fail(with: WebSocketTransportError.notConnected) } }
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
        if unfinishedSends == 0 {
            end(with: .failure(CancellationError()))
        } else {
            holdBackgroundTime()
        }
    }

    /// Ignores a visit that is already over: a newer one may be using the connection.
    private func leave(visit number: Int) {
        if visit?.number == number { leave() }
    }

    /// Asks iOS for time until the last message has its result and the connection is closed.
    private func holdBackgroundTime() {
        guard !holdsBackgroundTime else { return }
        holdsBackgroundTime = true
        // Throws nothing: the work does not.
        Task { [background = services.background] in try await background.run { await self.waitUntilAllSent() } }
    }

    private func waitUntilAllSent() async {
        while unfinishedSends > 0 {
            await withCheckedContinuation { allSent = $0 }
        }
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
        case .receipt:
            break  // Not acted on yet: a message counts as sent once it is written.
        }
    }

    /// Ends the connection, once: later calls, such as the reader's after leaving, change nothing. With a chat open,
    /// ``run()`` then fails the messages held back.
    private func end(with result: Result<Void, any Error>) {
        guard phase != .ended else { return }
        phase = .ended
        reader?.cancel()
        onEnd?()
        if let visit {
            self.visit = nil
            visit.end.resume(with: result)
        } else {
            queue.fail(with: WebSocketTransportError.notConnected)
        }
        disconnecting = Task { [transport] in await transport.disconnect() }
    }

    // MARK: - Sending

    /// Lazily ensures a PQXDH session, then encrypts and sends `content`. While connecting, all of that waits for the
    /// connection. Returns once the message has its result, which is stored and reported to ``onStatus``.
    func send(_ content: MessageContent, messageId: String) async {
        unfinishedSends += 1
        defer { sendFinished() }
        do {
            try await queue.run {
                try await ensureSession()
                try await transport.send(try encrypt(content, messageId: messageId))
            }
            report(.sent, for: messageId)
        } catch {
            Self.log.error(
                "Send failed messageId=\(messageId, privacy: .public) \(Log.kind(of: error), privacy: .public)")
            report(.failed, for: messageId)
        }
    }

    private func sendFinished() {
        unfinishedSends -= 1
        guard unfinishedSends == 0 else { return }
        if isLeft { end(with: .failure(CancellationError())) }
        allSent?.resume()
        allSent = nil
    }

    private func encrypt(_ content: MessageContent, messageId: String) throws -> MessageEnvelope {
        let payload = try services.crypto.encrypt(
            try content.serialized(), to: recipient.sub, deviceId: recipient.deviceId)
        return MessageEnvelope(
            messageId: messageId,
            toSub: recipient.sub,
            toDeviceId: recipient.deviceId,
            fromDeviceId: services.myDeviceId,
            messageType: payload.type,
            conversationId: conversationId,
            ciphertext: payload.ciphertext.base64EncodedString(),
            toIdentityKey: payload.recipientIdentityKey.base64EncodedString())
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

    /// Ensures a PQXDH session with `recipient` exists, establishing one only if needed.
    ///
    /// - Reuses a session already in the encrypted store (e.g. a re-entered thread), so we don't
    ///   re-run X3DH — which would burn another one-time prekey and reset the Double-Ratchet state.
    /// - Memoizes the in-flight establishment so concurrent sends await one shared attempt
    ///   instead of each fetching a bundle and establishing in parallel.
    private func ensureSession() async throws {
        if sessionEstablished { return }
        if services.establisher.hasSession(recipientSub: recipient.sub, deviceId: recipient.deviceId) {
            sessionEstablished = true
            return
        }
        if let existing = establishTask {
            try await existing.value
            return
        }
        let task = Task { [services, recipient] in
            let bundle = try await services.tokens.authorized {
                try await services.bundleClient.fetchBundle(sub: recipient.sub, accessToken: $0)
            }
            try services.establisher.establishOutbound(with: bundle, recipientSub: recipient.sub)
        }
        establishTask = task
        do {
            try await task.value
            sessionEstablished = true
        } catch {
            establishTask = nil  // allow a later send to retry establishment
            throw error
        }
    }
}
