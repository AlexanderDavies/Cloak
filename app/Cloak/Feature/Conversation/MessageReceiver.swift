import Foundation
import GRDB
import OSLog

/// A message for this device as it arrived, live or from the backlog. The server's `conversationId` is left out: it is
/// not trusted, and a wrong one would file the message where no screen looks.
struct ReceivedMessage: Sendable {
    let messageId: String
    let senderSub: String
    let senderDeviceId: UInt32
    let type: SignalMessageType
    /// Base64.
    let ciphertext: String
}

extension ReceivedMessage {
    init(_ message: BacklogMessage) {
        self.init(
            messageId: message.messageId, senderSub: message.fromSub, senderDeviceId: message.fromDeviceId,
            type: message.messageType, ciphertext: message.ciphertext)
    }

    init(_ envelope: MessageEnvelope, from senderSub: String) {
        self.init(
            messageId: envelope.messageId, senderSub: senderSub, senderDeviceId: envelope.fromDeviceId,
            type: envelope.messageType, ciphertext: envelope.ciphertext)
    }
}

enum ReceiveOutcome: Equatable, Sendable {
    case saved(StoredMessage)
    case alreadyStored
    /// This copy can never be opened. Its id is recorded until the user is told.
    case unopenable
}

protocol MessageReceiving: Sendable {
    /// Throws only when this iPhone's store failed; nothing has changed then, and the message can be received again.
    func receive(_ message: ReceivedMessage) throws -> ReceiveOutcome
}

/// The one way in for messages, live or from the backlog. Decrypting spends a message's key, so the check for a stored
/// copy, the decryption, the saving and the confirmation owed for it are one transaction.
struct MessageReceiver: MessageReceiving {
    private static let log = Log.logger(category: "conversation")

    private let crypto: MessageCrypto
    private let database: DatabaseQueue
    private let mySub: String
    private let now: @Sendable () -> Date

    /// - Parameters:
    ///   - database: holds both the messages and the keys that `crypto` uses.
    ///   - now: the time an unopened message is noticed at.
    init(crypto: MessageCrypto, database: DatabaseQueue, mySub: String,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.crypto = crypto
        self.database = database
        self.mySub = mySub
        self.now = now
    }

    func receive(_ message: ReceivedMessage) throws -> ReceiveOutcome {
        do {
            // Held for both transactions, so no other copy of the message is received in between.
            return try crypto.store.exclusively {
                do {
                    return try database.write { try open(message, in: $0) }
                } catch let error where !(error is DatabaseError) {
                    log("Message cannot be opened", message, error)
                    try database.write { try noteUnopened(message, in: $0) }
                    return .unopenable
                }
            }
        } catch {
            log("Receiving failed in the store", message, error)
            throw error
        }
    }

    private func open(_ message: ReceivedMessage, in connection: Database) throws -> ReceiveOutcome {
        if try GRDBMessageRepository.isStored(message.messageId, in: connection) {
            try ConfirmationRows.add(message.messageId, in: connection)
            return .alreadyStored
        }
        guard let ciphertext = Data(base64Encoded: message.ciphertext) else { throw OpenError.notBase64 }
        let content = try MessageContent.deserialize(crypto.decrypt(
            ciphertext, type: message.type, from: message.senderSub, deviceId: message.senderDeviceId,
            in: connection))
        let stored = StoredMessage(
            messageId: message.messageId, conversationId: ConversationKey.of([mySub, message.senderSub]),
            peerSub: message.senderSub, isMine: false, sentAt: content.sentAt, body: content.text, status: .sent)
        _ = try GRDBMessageRepository.insert(stored, in: connection)
        try ConfirmationRows.add(message.messageId, in: connection)
        try UnopenedRows.remove(message.messageId, in: connection)
        return .saved(stored)
    }

    /// A message the user was already told of arrives again when the server did not get its confirmation.
    private func noteUnopened(_ message: ReceivedMessage, in connection: Database) throws {
        let unopened = UnopenedMessage(messageId: message.messageId, peerSub: message.senderSub)
        let isNew = try UnopenedRows.note(unopened, at: now(), in: connection)
        if try !isNew && UnopenedRows.isTold(message.messageId, in: connection) {
            try ConfirmationRows.add(message.messageId, in: connection)
        }
    }

    private func log(_ failure: StaticString, _ message: ReceivedMessage, _ error: any Error) {
        Self.log.error(
            """
            \(String(describing: failure), privacy: .public) messageId=\(message.messageId, privacy: .public) \
            \(Log.kind(of: error), privacy: .public)
            """)
    }

    private enum OpenError: Error { case notBase64 }
}
