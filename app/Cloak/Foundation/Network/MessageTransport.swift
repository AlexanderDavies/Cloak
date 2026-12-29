import Foundation

/// Signal message type carried in the wire envelope.
/// Raw values match the libsignal integer wire representation.
enum SignalMessageType: Int, Codable, Sendable {
    case normal = 2
    case preKey = 3
}

/// Wire envelope (docs/contracts/fixtures: slice3-message-envelope.json as sent, slice3-message-delivery.json as
/// received).
/// `ciphertext` is base64 of opaque bytes; the client base64-decodes for display.
///
/// `conversationId` is the canonical hash of the two participant subs (see
/// `ConversationKey.of(_:)`); present on both the inbound and delivery frame. The server
/// **validates** it against the authenticated sender + `toSub` and drops the frame on mismatch,
/// so it must always be populated correctly by the caller.
///
/// `fromSub` is present only on the **delivery** frame (server→client), server-stamped from the
/// sender's validated JWT `sub`; it is `nil` on the **inbound** frame the client sends (the server
/// derives the sender itself). Being optional, it is omitted from the outbound JSON when `nil`
/// (synthesized `encodeIfPresent`), so the server's inbound DTO is unaffected. `toIdentityKey` is optional and
/// omitted the same way; the server accepts a message without it unchecked.
struct MessageEnvelope: Codable, Equatable, Sendable {
    let messageId: String
    let toSub: String
    let toDeviceId: UInt32
    let fromDeviceId: UInt32
    let messageType: SignalMessageType
    let conversationId: String
    let ciphertext: String
    let fromSub: String?
    /// The recipient's public identity key the ciphertext was made for, base64. Only on the frame the client sends.
    let toIdentityKey: String?

    init(
        messageId: String,
        toSub: String,
        toDeviceId: UInt32,
        fromDeviceId: UInt32,
        messageType: SignalMessageType,
        conversationId: String,
        ciphertext: String,
        fromSub: String? = nil,
        toIdentityKey: String? = nil
    ) {
        self.messageId = messageId
        self.toSub = toSub
        self.toDeviceId = toDeviceId
        self.fromDeviceId = fromDeviceId
        self.messageType = messageType
        self.conversationId = conversationId
        self.ciphertext = ciphertext
        self.fromSub = fromSub
        self.toIdentityKey = toIdentityKey
    }
}

extension MessageEnvelope {
    enum CodecError: Error { case encoding }

    /// JSON text for the WebSocket wire. Pure + testable (lives here, not in the URLSession adapter,
    /// so the coverage gate exercises the contract — not platform glue). Slashes are not escaped: base64 is full of
    /// them, and the server limits a frame's length.
    func jsonText() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let text = String(bytes: try encoder.encode(self), encoding: .utf8) else {
            throw CodecError.encoding
        }
        return text
    }

    /// Parses a wire JSON string into an envelope; throws a `DecodingError` when it isn't one.
    static func decode(text: String) throws -> MessageEnvelope {
        try JSONDecoder().decode(MessageEnvelope.self, from: Data(text.utf8))
    }
}

/// Errors a ``MessageTransport`` surfaces about its connection.
enum WebSocketTransportError: Error {
    /// `send`, `ping` or `inbound` was called without a connection.
    case notConnected
    /// The server ended the connection with a close frame, other than for going away or for being unable to store: it
    /// may have objected to what it was sent.
    case closedByServer

    /// `nil` when the server went away (1001) or cannot store messages for now (4503), and when no close frame came:
    /// then the connection was lost. No close frame is 0, or the codes 1006 and 1015, which no frame carries.
    /// URLSession reports 1012 (restart), 1013 and 1014 as 1005, like a frame without a code, so those count as closed
    /// by the server; codes from 4000 up arrive as sent. 1012 is `nil` too, should it ever arrive.
    init?(closeCode: Int) {
        switch closeCode {
        case 0, 1001, 1006, 1012, 1015, 4503: return nil
        default: self = .closedByServer
        }
    }
}

/// The network/WebSocket boundary (keel-ios:api-and-errors). Tests mock this; the app never talks
/// to a live backend in tests (keel-ios:testing).
protocol MessageTransport: Sendable {
    /// Returns once the connection is open. Throws `HTTPStatusError` with the server's status (401 for a refused
    /// token) when the server refuses it, and never waits forever.
    func connect(accessToken: String) async throws
    func send(_ envelope: MessageEnvelope) async throws
    /// Stream of the server's frames: delivered messages and receipts. **Single-subscriber:** call once, after
    /// `connect` returns; frames that arrived in between are kept for it. A second call supersedes the first
    /// (multi-subscriber fan-out is a later-slice concern).
    /// The stream **finishes throwing** when the underlying transport fails, so the consumer can
    /// surface the error instead of hanging forever (never silently drop messages — root CLAUDE.md), with
    /// `WebSocketTransportError.closedByServer` when the server closed it.
    func inbound() async -> AsyncThrowingStream<InboundFrame, Error>
    /// Returns when the server's pong has come. Throws when the connection ends first, but does not limit the wait.
    func ping() async throws
    func disconnect() async
}
