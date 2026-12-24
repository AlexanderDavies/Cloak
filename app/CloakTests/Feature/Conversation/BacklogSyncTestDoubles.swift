import Foundation
@testable import Cloak

// Test doubles for BacklogSyncTests.
final class FakeMessageHistoryClient: MessageHistoryClient, @unchecked Sendable {
    private var pages: [BacklogPage]
    private(set) var requestedCursors: [String?] = []
    private(set) var accessTokens: [String] = []
    /// The request (counting from 1) to refuse with 401.
    private let refusedRequest: Int?

    init(pages: [BacklogPage], refusedRequest: Int? = nil) {
        self.pages = pages
        self.refusedRequest = refusedRequest
    }

    func fetchHistory(cursor: String?, limit: Int, accessToken: String) async throws -> BacklogPage {
        requestedCursors.append(cursor)
        accessTokens.append(accessToken)
        if requestedCursors.count == refusedRequest { throw HTTPStatusError(status: 401) }
        guard !pages.isEmpty else { return BacklogPage(messages: [], hasMore: false) }
        return pages.removeFirst()
    }
}

struct FailingMessageHistoryClient: MessageHistoryClient {
    private struct Offline: Error {}

    func fetchHistory(cursor: String?, limit: Int, accessToken: String) async throws -> BacklogPage {
        throw Offline()
    }
}

/// `contains` always fails, standing in for a database read fault during the dedupe check.
struct ContainsThrowingRepository: MessageRepository {
    private struct ReadFailure: Error {}

    func save(_ message: StoredMessage) throws {}
    func contains(messageId: String) throws -> Bool { throw ReadFailure() }
    func updateStatus(messageId: String, status: MessageStatus) throws {}
    func loadThread(conversationId: String) throws -> [StoredMessage] { [] }
    func latestPerConversation() throws -> [StoredMessage] { [] }
}

/// `save` always fails, standing in for a local database write fault after a successful decrypt.
struct SaveThrowingRepository: MessageRepository {
    private struct WriteFailure: Error {}

    func save(_ message: StoredMessage) throws { throw WriteFailure() }
    func contains(messageId: String) throws -> Bool { false }
    func updateStatus(messageId: String, status: MessageStatus) throws {}
    func loadThread(conversationId: String) throws -> [StoredMessage] { [] }
    func latestPerConversation() throws -> [StoredMessage] { [] }
}

/// Stands in for the live path winning the race: by the time the backlog decrypts, the message has
/// been stored by live delivery and its key is spent, so the decrypt throws.
struct LiveRaceCrypto: MessageCrypting {
    let repository: MessageRepository
    let conversationId: String

    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        EncryptedPayload(ciphertext: plaintext, type: .normal, recipientIdentityKey: Data())
    }

    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32) throws
        -> Data {
        try repository.save(StoredMessage(
            messageId: "m1", conversationId: conversationId, peerSub: senderSub, isMine: false,
            sentAt: Date(timeIntervalSince1970: 5), body: "arrived live", status: .sent))
        throw FakeCryptoError.decryptFailed
    }
}

enum FakeCryptoError: Error {
    case decryptFailed
}

final class FakeMessageCrypto: MessageCrypting, @unchecked Sendable {
    private let decryptResult: Data
    private let failingCiphertexts: Set<Data>
    private let failsEveryDecrypt: Bool
    private(set) var decryptCallCount = 0

    init(decryptResult: Data, failingCiphertexts: Set<Data> = [], failsEveryDecrypt: Bool = false) {
        self.decryptResult = decryptResult
        self.failingCiphertexts = failingCiphertexts
        self.failsEveryDecrypt = failsEveryDecrypt
    }

    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        EncryptedPayload(ciphertext: plaintext, type: .normal, recipientIdentityKey: Data())
    }

    func decrypt(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32) throws
        -> Data {
        decryptCallCount += 1
        if failsEveryDecrypt || failingCiphertexts.contains(ciphertext) { throw FakeCryptoError.decryptFailed }
        return decryptResult
    }
}
