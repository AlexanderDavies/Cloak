import Foundation
@testable import Cloak

/// Answers for one contact as the real server does: a message made for another key than their registered one is
/// refused, any other is stored. Gives out the bundle of their current keys.
@MainActor
final class ContactServer: PreKeyBundleClient {
    var contact: Install { didSet { bundlesGiven = 0 } }
    /// Refuses messages for the current key too.
    var refusesEverything = false
    /// The status of every answer to a key fetch while it is set.
    var failure: Int?
    var forgery: ForgedSignature?
    /// Whether each fetch waits for ``releaseFetch()``.
    var holdsFetches = false
    var withholdsReceipts = false
    var withheld: [MessageReceipt] = []
    let fetches = EventCount()
    private var stored: [(envelope: MessageEnvelope, contact: Install)] = []
    /// The bundles given for the current keys, each with a one-time prekey of its own. Bob's first is behind the chat
    /// that Alice and Bob had before.
    private var bundlesGiven = 1
    private var held: CheckedContinuation<Void, Never>?

    init(contact: Install) { self.contact = contact }

    /// Returns no outcome when the receipt is withheld.
    func receive(_ envelope: MessageEnvelope) -> MessageReceipt.Outcome? {
        let isCurrent = envelope.toIdentityKey == contact.identityKey.base64EncodedString()
        let outcome: MessageReceipt.Outcome = isCurrent && !refusesEverything ? .accepted : .recipientKeysChanged
        if outcome == .accepted { stored.append((envelope, contact)) }
        guard withholdsReceipts else { return outcome }
        withheld.append(MessageReceipt(messageId: envelope.messageId, outcome: outcome))
        return nil
    }

    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle {
        if holdsFetches {
            await withCheckedContinuation { continuation in
                held = continuation
                fetches.record()
            }
        } else {
            fetches.record()
        }
        if let failure { throw HTTPStatusError(status: failure) }
        defer { bundlesGiven += 1 }
        return contact.bundle(oneTimePreKey: bundlesGiven, forging: forgery)
    }

    func releaseFetch() {
        held?.resume()
        held = nil
    }

    /// Opens every stored message in the order it came, each with the keys it was accepted for, and returns the texts.
    /// Call once: a message opens only once.
    func openStored() throws -> [String] {
        try stored.map { envelope, contact in
            let ciphertext = Data(base64Encoded: envelope.ciphertext) ?? Data()
            let plaintext = try contact.crypto.decrypt(
                ciphertext, type: envelope.messageType, from: "alice", deviceId: 1)
            return try MessageContent.deserialize(plaintext).text
        }
    }
}

/// Real sessions that tell when one was replaced. Only a queue uses them, on the main actor.
@MainActor
final class WatchedSessions: SessionEstablishing {
    let replacements = EventCount()
    private nonisolated let sessions: SessionEstablisher

    init(_ sessions: SessionEstablisher) { self.sessions = sessions }

    nonisolated func establishOutbound(with bundle: RemotePreKeyBundle, recipientSub: String) throws {
        try sessions.establishOutbound(with: bundle, recipientSub: recipientSub)
    }

    nonisolated func replaceSession(with bundle: RemotePreKeyBundle, recipientSub: String) throws {
        MainActor.assumeIsolated { replacements.record() }
        try sessions.replaceSession(with: bundle, recipientSub: recipientSub)
    }

    nonisolated func hasSession(recipientSub: String, deviceId: UInt32) throws -> Bool {
        try sessions.hasSession(recipientSub: recipientSub, deviceId: deviceId)
    }

    nonisolated func storedKey(recipientSub: String, deviceId: UInt32) throws -> Data? {
        try sessions.storedKey(recipientSub: recipientSub, deviceId: deviceId)
    }
}
