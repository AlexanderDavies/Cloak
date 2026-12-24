import Foundation
import OSLog

/// A single message bubble rendered in the chat thread.
struct ChatBubble: Identifiable, Equatable, Sendable {
    let id: String
    let text: String
    let isMine: Bool
    let sentAt: Date
    var status: MessageStatus
}

/// Drives the chat thread screen: compose, encrypt, send, receive, and decrypt messages, backed by
/// the local encrypted history (`MessageRepository`) as the authoritative source of truth.
///
/// On first `send`, the view model lazily establishes a PQXDH session with the recipient
/// (fetching their pre-key bundle and calling the `SessionEstablisher`). The first encrypted
/// envelope is a `PreKeySignalMessage` (type `.preKey`); subsequent messages use the normal
/// Double-Ratchet path (type `.normal`).
///
/// keel-ios:screens-and-design-system: `@Observable` VM — all behaviour here; the view is a dumb pass-through.
/// keel-ios:concurrency: `@MainActor` for Swift 6 strict concurrency.
/// app/CLAUDE.md encryption boundary: Encryption/decryption happen here; plaintext never crosses
/// the transport boundary.
/// keel-ios:api-and-errors: Every error path surfaces on `self.error`; nothing is silently dropped.
@MainActor @Observable final class ChatThreadViewModel {
    private static let log = Log.logger(category: "conversation")
    /// Shown for an inbound message that cannot be opened; the error's own text never reaches the screen.
    private static let unreadableMessage = "A message couldn't be opened on this device and was skipped."

    private static let connectFailedMessage = "Couldn't connect for new messages. Reopen the conversation to retry."
    private static let sendFailedMessage = "Your message couldn't be sent."

    /// Ordered (by `sentAt`) list of message bubbles in this thread.
    private(set) var bubbles: [ChatBubble] = []
    /// Non-nil when a transport, encrypt, or decrypt operation fails.
    private(set) var error: String?
    /// Goes up when the ended connection is wanted again; the view then runs ``start()`` again.
    private(set) var restartCount = 0

    private let recipient: ResolvedRecipient
    private let myDeviceId: UInt32
    private let repository: MessageRepository
    private let mySub: String
    private let bundleClient: PreKeyBundleClient
    private let establisher: SessionEstablishing
    private let crypto: MessageCrypting
    private let transport: MessageTransport
    private let tokens: any AccessTokens

    /// Canonical id shared with the server (`ConversationKey.of`), computed once from the two
    /// participant subs — cheap and immutable for the lifetime of this thread.
    private let conversationId: String

    /// Whether a PQXDH session is already established with `recipient`.
    /// Excluded from observation — this is an internal implementation flag, not view state.
    @ObservationIgnored private var sessionEstablished = false

    /// In-flight session establishment, memoized so concurrent `send`s share one establishment
    /// (rather than each fetching a bundle + re-running X3DH, consuming extra one-time prekeys).
    @ObservationIgnored private var establishTask: Task<Void, Error>?

    /// The connection attempt in progress, by its number; `nil` when there is none.
    @ObservationIgnored private var attempt: Int?
    @ObservationIgnored private var attemptCount = 0
    /// The user has signed in again since the attempt in progress began, so its failure may be the old sign-in's.
    @ObservationIgnored private var connectsOnceMore = false
    /// The open connection, by its attempt's number; `nil` once it has ended.
    @ObservationIgnored private var connection: Int?
    /// Messages sent while connecting, oldest first, each waiting for its turn to go out.
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, any Error>] = []
    /// Whether a message that waited is going out now, so the next one waits for it.
    @ObservationIgnored private var isSendingWaiting = false

    init(
        recipient: ResolvedRecipient,
        myDeviceId: UInt32,
        repository: MessageRepository,
        mySub: String,
        bundleClient: PreKeyBundleClient,
        establisher: SessionEstablishing,
        crypto: MessageCrypting,
        transport: MessageTransport,
        tokens: any AccessTokens
    ) {
        self.recipient = recipient
        self.myDeviceId = myDeviceId
        self.repository = repository
        self.mySub = mySub
        self.bundleClient = bundleClient
        self.establisher = establisher
        self.crypto = crypto
        self.transport = transport
        self.tokens = tokens
        self.conversationId = ConversationKey.of([mySub, recipient.sub])
    }

    /// Restores this thread from local encrypted history (call from the view's `.task`, before `start`). Called again,
    /// it adds what has been stored since and keeps what is on screen, some of which may not be stored.
    ///
    /// A read failure surfaces on `self.error` and leaves `bubbles` untouched — local history is
    /// authoritative (decrypt-once means the server cannot re-serve it), so a failed read must never
    /// be presented as "this conversation is empty," and must never clobber a bubble already on
    /// screen from a live message that arrived first.
    func loadHistory() {
        do {
            let stored = try repository.loadThread(conversationId: conversationId).map {
                ChatBubble(id: $0.messageId, text: $0.body, isMine: $0.isMine, sentAt: $0.sentAt, status: $0.status)
            }
            if bubbles.isEmpty {
                bubbles = stored
            } else {
                let shown = Set(bubbles.map(\.id))
                stored.filter { !shown.contains($0.id) }.forEach(insert)
            }
        } catch {
            Self.log.error("History read failed \(Log.kind(of: error), privacy: .public)")
            self.error = "Couldn't load this conversation from this device. Reopen it to retry."
        }
    }

    /// Connects the transport, then subscribes to the inbound stream and routes each delivered message to
    /// `receive(_:)`.
    ///
    /// Lifecycle (called from the view's `.task` modifier, again for each new ``restartCount``):
    /// 1. Connects with a token from `tokens`, renewing it and connecting once more if the server refuses it.
    /// 2. Opens the inbound stream and iterates until the transport fails or the task is cancelled.
    ///
    /// Maps a terminal stream error to `self.error` (keel-ios:api-and-errors: surfaced-error discipline —
    /// never silently drop). `CancellationError` is swallowed because it indicates the view was
    /// dismissed, not a messaging failure.
    func start() async {
        var current: Int?
        defer { if connection == current { connection = nil } }
        do {
            current = try await connect()
            let stream = await transport.inbound()
            for try await frame in stream {
                switch frame {
                case let .message(envelope): await receive(envelope)
                case .receipt: break  // Not acted on yet: a message counts as sent once it is written.
                }
            }
        } catch is CancellationError {
            // View dismissed — not an error to surface.
        } catch {
            Self.log.error("Inbound stream failed \(Log.kind(of: error), privacy: .public)")
            self.error = Self.connectFailedMessage
        }
    }

    /// Opens the connection, retried once after a 401, then lets the messages that waited for it go out, or fails
    /// them. Closing the chat fails them at once, without waiting for a renewal or handshake to notice. Returns the
    /// attempt's number.
    private func connect() async throws -> Int {
        attemptCount += 1
        let current = attemptCount
        attempt = current
        do {
            try await withTaskCancellationHandler {
                try await openConnection()
                try Task.checkCancellation()
            } onCancel: {
                Task { @MainActor [weak self] in self?.finish(current, with: .failure(CancellationError())) }
            }
            finish(current, with: .success(()))
            return current
        } catch {
            finish(current, with: .failure(error))
            throw error
        }
    }

    /// Ignores an attempt that is already over or was replaced by a newer one, which the messages then wait for.
    private func finish(_ finished: Int, with result: Result<Void, any Error>) {
        guard attempt == finished else { return }
        attempt = nil
        switch result {
        case .success:
            connection = finished
            // The ended connection's error can arrive after the user signed in again.
            if error == Self.connectFailedMessage { error = nil }
            if !isSendingWaiting { sendNextWaiting() }
        case let .failure(error):
            let failed = waiting
            waiting = []
            for message in failed { message.resume(throwing: error) }
        }
    }

    /// Runs `deliver` at once, or, while connecting, once connected and after the messages sent before it. One at a
    /// time, so they are encrypted and sent in order. Throws without running it when the attempt fails.
    private func whenConnected(_ deliver: () async throws -> Void) async throws {
        guard attempt != nil || isSendingWaiting else { return try await deliver() }
        try await withCheckedThrowingContinuation { waiting.append($0) }
        defer { sendNextWaiting() }
        try await deliver()
    }

    private func sendNextWaiting() {
        isSendingWaiting = attempt == nil && !waiting.isEmpty
        if isSendingWaiting { waiting.removeFirst().resume() }
    }

    /// Lazily ensures a PQXDH session, then encrypts and sends `text`. While the chat is connecting, all of that
    /// waits for the connection.
    ///
    /// On the first call to a new peer:
    /// 1. Fetches the recipient's pre-key bundle via `bundleClient`.
    /// 2. Runs PQXDH via `establisher` to write the outbound session into the store.
    /// 3. Encrypts with Signal's encrypt (first result is a `PreKeySignalMessage`).
    ///
    /// Persists a `sending` row and inserts the bubble **before** `ensureSession()` — session
    /// establishment fetches the recipient's pre-key bundle over the network, so it fails in the
    /// ordinary offline/server-down case, and that is still a transport failure by the same "leave a
    /// `failed` row, never silently lose the message" contract as a failure after the send. Any
    /// failure surfaces on `self.error` (never silently dropped — root CLAUDE.md §key-principles).
    func send(_ text: String) async {
        let messageId = UUID().uuidString.lowercased()  // the one form the server returns
        let content = MessageContent(sentAt: Date(), text: text)
        let stored = StoredMessage(
            messageId: messageId, conversationId: conversationId, peerSub: recipient.sub,
            isMine: true, sentAt: content.sentAt, body: text, status: .sending)
        do {
            try repository.save(stored)
            insert(ChatBubble(id: messageId, text: text, isMine: true, sentAt: content.sentAt, status: .sending))
            try await whenConnected {
                try await ensureSession()
                try await transport.send(try encrypt(content, messageId: messageId))
            }
            storeStatus(messageId, .sent)
            setStatus(messageId, .sent)
        } catch {
            storeStatus(messageId, .failed)
            setStatus(messageId, .failed)
            Self.log.error(
                "Send failed messageId=\(messageId, privacy: .public) \(Log.kind(of: error), privacy: .public)")
            self.error = Self.sendFailedMessage
        }
    }

    private func encrypt(_ content: MessageContent, messageId: String) throws -> MessageEnvelope {
        let payload = try crypto.encrypt(try content.serialized(), to: recipient.sub, deviceId: recipient.deviceId)
        return MessageEnvelope(
            messageId: messageId,
            toSub: recipient.sub,
            toDeviceId: recipient.deviceId,
            fromDeviceId: myDeviceId,
            messageType: payload.type,
            conversationId: conversationId,
            ciphertext: payload.ciphertext.base64EncodedString())
    }

    /// Records a send's outcome. A failed write is logged by message id and leaves the stored row as it
    /// was: the bubble still shows the outcome, and a row left `sending` is marked failed on next launch.
    private func storeStatus(_ messageId: String, _ status: MessageStatus) {
        do {
            try repository.updateStatus(messageId: messageId, status: status)
        } catch {
            Self.log.error(
                """
                Status write failed messageId=\(messageId, privacy: .public) \
                status=\(status.rawValue, privacy: .public) \(Log.kind(of: error), privacy: .public)
                """)
        }
    }

    /// Ensures a PQXDH session with `recipient` exists, establishing one only if needed.
    ///
    /// - Reuses a session already in the encrypted store (e.g. a re-entered thread), so we don't
    ///   re-run X3DH — which would burn another one-time prekey and reset the Double-Ratchet state.
    /// - Memoizes the in-flight establishment so concurrent `send`s await one shared attempt
    ///   instead of each fetching a bundle and establishing in parallel.
    private func ensureSession() async throws {
        if sessionEstablished { return }
        if establisher.hasSession(recipientSub: recipient.sub, deviceId: recipient.deviceId) {
            sessionEstablished = true
            return
        }
        if let existing = establishTask {
            try await existing.value
            return
        }
        let task = Task { [bundleClient, establisher, tokens, recipient] in
            let bundle = try await tokens.authorized {
                try await bundleClient.fetchBundle(sub: recipient.sub, accessToken: $0)
            }
            try establisher.establishOutbound(with: bundle, recipientSub: recipient.sub)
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

    /// Decrypts an inbound envelope, persists it, and inserts a non-mine bubble at its sentAt-sorted
    /// position.
    ///
    /// The delivery frame's server-stamped `fromSub` identifies the real sender. All of a user's
    /// inbound traffic arrives on one stream, so frames from anyone other than this thread's peer
    /// are ignored here rather than mis-decrypted against the wrong session (multi-thread routing
    /// is a later-slice concern). Decrypt failures surface on `self.error` and do NOT crash the
    /// inbound stream (surfaced-error discipline, keel-ios:api-and-errors).
    func receive(_ env: MessageEnvelope) async {
        // `fromSub` is nil only on frames that predate the delivery contract; fall back to the peer.
        let senderSub = env.fromSub ?? recipient.sub
        guard senderSub == recipient.sub else { return }
        guard let ciphertextData = Data(base64Encoded: env.ciphertext) else {
            Self.log.error("Inbound ciphertext not base64 messageId=\(env.messageId, privacy: .public)")
            error = Self.unreadableMessage
            return
        }
        do {
            let plaintext = try crypto.decrypt(
                ciphertextData, type: env.messageType, from: senderSub, deviceId: env.fromDeviceId)
            let content = try MessageContent.deserialize(plaintext)
            // Keyed on the locally-derived `conversationId`, not `env.conversationId`: the server is
            // untrusted with content, and `senderSub == recipient.sub` above already proves the local
            // value is correct for this thread — a wrong/empty server-supplied id here would write
            // unrecoverable (decrypt-once) plaintext into a conversation no screen can ever query.
            let bubble = ChatBubble(
                id: env.messageId, text: content.text, isMine: false, sentAt: content.sentAt, status: .sent)
            do {
                try repository.saveRetrying(StoredMessage(
                    messageId: env.messageId, conversationId: conversationId, peerSub: senderSub,
                    isMine: false, sentAt: content.sentAt, body: content.text, status: .sent))
            } catch {
                // The key is spent, so this plaintext is the only copy: show it rather than drop it.
                Self.log.error(
                    """
                    Inbound save failed messageId=\(env.messageId, privacy: .public) \
                    \(Log.kind(of: error), privacy: .public)
                    """)
                self.error = "A message couldn't be saved on this device and won't be kept after you leave."
            }
            insert(bubble)
        } catch {
            Self.log.error(
                """
                Inbound open failed messageId=\(env.messageId, privacy: .public) \
                \(Log.kind(of: error), privacy: .public)
                """)
            self.error = Self.unreadableMessage
        }
    }

    /// Inserts a bubble at its sentAt-sorted position (late arrivals slot in, not appended).
    ///
    /// Guards against a duplicate id: the same message can reach this thread twice — once via the
    /// live stream and once via the backlog pull (or `loadHistory`) — and the repository's `save`
    /// dedupes at the storage layer, but the in-memory bubble list needs its own guard so the two
    /// paths can never double-render.
    private func insert(_ bubble: ChatBubble) {
        guard !bubbles.contains(where: { $0.id == bubble.id }) else { return }
        let insertIndex = bubbles.firstIndex { $0.sentAt > bubble.sentAt } ?? bubbles.endIndex
        bubbles.insert(bubble, at: insertIndex)
    }

    private func setStatus(_ id: String, _ status: MessageStatus) {
        guard let bubbleIndex = bubbles.firstIndex(where: { $0.id == id }) else { return }
        bubbles[bubbleIndex].status = status
    }
}

// MARK: - Signing in again

extension ChatThreadViewModel {
    /// Catches up after an ended sign-in: connects again unless a connection is open, and clears the errors of the old
    /// one. Failed messages stay failed, for the user to send again.
    func signedInAgain() {
        if error == Self.connectFailedMessage || error == Self.sendFailedMessage { error = nil }
        if attempt != nil {
            connectsOnceMore = true
        } else if connection == nil {
            restartCount += 1
        }
    }

    /// Tries once more, within the same attempt, for each time the user signed in again while it failed.
    private func openConnection() async throws {
        while true {
            connectsOnceMore = false
            do {
                return try await tokens.authorized { [transport] in try await transport.connect(accessToken: $0) }
            } catch where connectsOnceMore {
                try Task.checkCancellation()
                Self.log.notice("Connecting again after a new sign-in \(Log.kind(of: error), privacy: .public)")
            }
        }
    }
}
