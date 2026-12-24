import Foundation

/// The server's answer to one message this device sent (docs/contracts/slice3-message-envelope.md, "Receipt frame").
struct MessageReceipt: Equatable, Sendable, Decodable {
    enum Outcome: String, Equatable, Sendable, Decodable {
        case accepted, recipientKeysChanged, rejected

        /// An outcome added after this build means the message was not accepted as far as it can tell.
        init(from decoder: any Decoder) throws {
            self = Outcome(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .rejected
        }
    }

    let messageId: String
    let outcome: Outcome
}

/// A text frame from the server: a delivered message, or the receipt for a sent one.
enum InboundFrame: Equatable, Sendable {
    case message(MessageEnvelope)
    case receipt(MessageReceipt)

    /// Only a receipt has a `type`. Throws a `DecodingError` for text that is neither a receipt nor an envelope.
    static func decode(text: String) throws -> InboundFrame {
        let data = Data(text.utf8)
        guard try JSONDecoder().decode(Kind.self, from: data).type == "receipt" else {
            return .message(try MessageEnvelope.decode(text: text))
        }
        return .receipt(try JSONDecoder().decode(MessageReceipt.self, from: data))
    }

    private struct Kind: Decodable { let type: String? }
}
