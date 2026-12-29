import Foundation
import GRDB
import Testing
@testable import Cloak

/// Alice's phone, receiving from Bob with real libsignal stores. Her keys and messages share one database, as in the
/// app.
struct ReceivingPhone {
    static let sentAt = Date(timeIntervalSince1970: 5)

    let alice: Install
    let bob: Install
    let messages: GRDBMessageRepository
    let receiver: MessageReceiver
    let confirmations: GRDBConfirmationStore
    let unopened: GRDBUnopenedMessageStore

    init(_ kind: MessageReceiverTests.Kind = .later) throws {
        switch kind {
        case .first:
            (alice, bob) = (try Install("alice"), try Install("bob"))
            try bob.establisher.establishOutbound(with: alice.bundle(), recipientSub: "alice")
        case .later:
            (alice, bob) = try Install.chattingPair()
        }
        messages = try GRDBMessageRepository(database: alice.database)
        receiver = MessageReceiver(
            crypto: alice.crypto, database: alice.database, mySub: "alice", now: { Date(timeIntervalSince1970: 100) })
        confirmations = GRDBConfirmationStore(database: alice.database)
        unopened = GRDBUnopenedMessageStore(database: alice.database)
    }

    func bobWrites(_ text: String, id: String = "m1") throws -> ReceivedMessage {
        ReceivedMessage(try encrypted(text), id: id)
    }

    /// A message from Bob whose last byte, part of its MAC, was changed on the way.
    func tampered(id: String) throws -> ReceivedMessage {
        let payload = try encrypted("tampered with")
        var ciphertext = payload.ciphertext
        ciphertext[ciphertext.index(before: ciphertext.endIndex)] ^= 0xFF
        return ReceivedMessage(
            messageId: id, senderSub: "bob", senderDeviceId: 1, type: payload.type,
            ciphertext: ciphertext.base64EncodedString())
    }

    private func encrypted(_ text: String) throws -> EncryptedPayload {
        try bob.crypto.encrypt(
            try MessageContent(sentAt: Self.sentAt, text: text).serialized(), to: "alice", deviceId: 1)
    }

    func stored() throws -> [StoredMessage] {
        try messages.loadThread(conversationId: ConversationKey.of(["alice", "bob"]))
    }

    func expectSaved(_ message: ReceivedMessage, _ text: String, sourceLocation: SourceLocation = #_sourceLocation)
        throws {
        let outcome = try receiver.receive(message)
        guard case .saved(let saved) = outcome else {
            Issue.record("Expected .saved, got \(outcome)", sourceLocation: sourceLocation)
            return
        }
        #expect(saved.body == text, sourceLocation: sourceLocation)
        #expect(try confirmations.pending(limit: 200).contains(message.messageId), sourceLocation: sourceLocation)
    }

    func execute(_ sql: String) throws { try alice.database.write { try $0.execute(sql: sql) } }

    /// Makes one kind of write fail, such as "INSERT ON message", until ``stopRefusing()``.
    func refuse(_ write: String) throws {
        try execute("CREATE TRIGGER refuse BEFORE \(write) BEGIN SELECT RAISE(ABORT, 'refused'); END")
    }

    func stopRefusing() throws { try execute("DROP TRIGGER refuse") }
}

extension ReceivedMessage {
    /// From Bob.
    init(_ payload: EncryptedPayload, id: String) {
        self.init(
            messageId: id, senderSub: "bob", senderDeviceId: 1, type: payload.type,
            ciphertext: payload.ciphertext.base64EncodedString())
    }
}
