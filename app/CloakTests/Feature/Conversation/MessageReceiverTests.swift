import Foundation
import GRDB
import LibSignalClient
import Testing
@testable import Cloak

/// Receiving on real libsignal stores and a real encrypted database, which also holds the messages.
@Suite struct MessageReceiverTests {
    /// The first message of a session uses a one-time prekey, and a later one the session's ratchet.
    enum Kind: CaseIterable { case first, later }

    @Test("spec:message-history/second-copy-is-skipped", arguments: Kind.allCases)
    func secondCopy_isNotDecrypted(kind: Kind) throws {
        let phone = try ReceivingPhone(kind)
        let message = try phone.bobWrites("hello", id: "ABC-1")
        let expected = StoredMessage(
            messageId: "ABC-1", conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob", isMine: false,
            sentAt: ReceivingPhone.sentAt, body: "hello", status: .sent)

        #expect(try phone.receiver.receive(message) == .saved(expected))
        try phone.confirmations.remove(["abc-1"])
        // Decrypting it again would fail, because its key is spent.
        #expect(try phone.receiver.receive(message) == .alreadyStored)

        #expect(try phone.stored() == [expected])
        #expect(try phone.confirmations.pending(limit: 200) == ["abc-1"])
        #expect(try phone.unopened.untold(from: nil).isEmpty)
    }

    @Test("spec:message-history/same-message-both-ways-at-once", arguments: Kind.allCases)
    func bothWaysAtOnce_decryptsOnce(kind: Kind) async throws {
        let phone = try ReceivingPhone(kind)
        let message = try phone.bobWrites("hello")
        let receiver = phone.receiver

        let outcomes = try await withThrowingTaskGroup(of: ReceiveOutcome.self) { group in
            for _ in 0..<2 { group.addTask { try receiver.receive(message) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }

        let stored = try phone.stored()
        #expect(stored.map(\.body) == ["hello"])
        #expect(outcomes.contains(.alreadyStored))
        #expect(outcomes.contains(.saved(try #require(stored.first))))
        #expect(try phone.unopened.untold(from: nil).isEmpty)
    }

    // MARK: - The store fails

    @Test("spec:message-history/failed-save-loses-nothing", arguments: Kind.allCases)
    func failedSave_messageStillOpensAfterwards(kind: Kind) throws {
        let phone = try ReceivingPhone(kind)
        let message = try phone.bobWrites("hello")
        let before = try phone.alice.trustState(of: "bob")
        try phone.refuse("INSERT ON message")

        #expect(throws: DatabaseError.self) { try phone.receiver.receive(message) }

        #expect(try phone.alice.trustState(of: "bob") == before)
        try phone.stopRefusing()
        try phone.expectSaved(message, "hello")
    }

    @Test("spec:message-history/unsaved-message-is-not-confirmed", arguments: Kind.allCases)
    func failedSave_queuesNoConfirmation(kind: Kind) throws {
        let phone = try ReceivingPhone(kind)
        let message = try phone.bobWrites("hello")
        try phone.refuse("INSERT ON message")

        #expect(throws: DatabaseError.self) { try phone.receiver.receive(message) }

        #expect(try phone.confirmations.pending(limit: 200).isEmpty)
        #expect(try phone.unopened.untold(from: nil).isEmpty)
        #expect(try phone.stored().isEmpty)
    }

    /// Also pins that libsignal passes on the error its store threw, rather than one of its own.
    @Test("spec:message-history/store-failure-is-not-an-unopened-message", arguments: Kind.allCases)
    func failedKeyRead_isNotUnopened(kind: Kind) throws {
        let phone = try ReceivingPhone(kind)
        let message = try phone.bobWrites("hello")
        try phone.execute("ALTER TABLE session RENAME TO session_away")

        #expect(throws: DatabaseError.self) { try phone.receiver.receive(message) }

        #expect(try phone.unopened.untold(from: nil).isEmpty)
        #expect(try phone.confirmations.pending(limit: 200).isEmpty)
        try phone.execute("ALTER TABLE session_away RENAME TO session")
        try phone.expectSaved(message, "hello")
    }

    @Test(arguments: ["prekey", "signed_prekey", "kyber_prekey", "peer_identity"])
    func failedRead_ofAnyKey_isNotUnopened(table: String) throws {
        let phone = try ReceivingPhone(.first)
        let message = try phone.bobWrites("hello")
        try phone.execute("ALTER TABLE \(table) RENAME TO key_away")

        #expect(throws: DatabaseError.self) { try phone.receiver.receive(message) }

        #expect(try phone.unopened.untold(from: nil).isEmpty)
        try phone.execute("ALTER TABLE key_away RENAME TO \(table)")
        try phone.expectSaved(message, "hello")
    }

    @Test(arguments: [
        "INSERT ON peer_identity", "INSERT ON session", "DELETE ON prekey", "INSERT ON pending_confirmation"
    ])
    func failedWrite_atAnyStep_changesNothing(write: String) throws {
        let phone = try ReceivingPhone(.first)
        let message = try phone.bobWrites("hello")
        let before = try phone.alice.trustState(of: "bob")
        try phone.refuse(write)

        #expect(throws: DatabaseError.self) { try phone.receiver.receive(message) }

        #expect(try phone.alice.trustState(of: "bob") == before)
        #expect(try phone.stored().isEmpty)
        #expect(try phone.unopened.untold(from: nil).isEmpty)
        try phone.stopRefusing()
        try phone.expectSaved(message, "hello")
    }

    @Test func unopenable_thatCannotBeNoted_throws() throws {
        let phone = try ReceivingPhone(.later)
        let message = try phone.tampered(id: "m1")
        try phone.refuse("INSERT ON unopened_message")

        #expect(throws: DatabaseError.self) { try phone.receiver.receive(message) }
    }

    @Test func databaseClosed_throws() throws {
        let phone = try ReceivingPhone(.later)
        let message = try phone.bobWrites("hello")
        try phone.alice.database.close()

        #expect(throws: DatabaseError.self) { try phone.receiver.receive(message) }
    }

    // MARK: - Messages that cannot be opened

    @Test func unopenable_isNotedOnce() throws {
        let phone = try ReceivingPhone(.later)
        let message = try phone.tampered(id: "ABC-1")

        #expect(try phone.receiver.receive(message) == .unopenable)
        #expect(try phone.receiver.receive(message) == .unopenable)

        #expect(try phone.unopened.untold(from: nil) == [UnopenedMessage(messageId: "abc-1", peerSub: "bob")])
        #expect(try phone.confirmations.pending(limit: 200).isEmpty)
        #expect(try phone.stored().isEmpty)
    }

    /// The server still has its copy, so the first confirmation did not reach it.
    @Test func unopenable_afterTheUserWasTold_isConfirmedAgain() throws {
        let phone = try ReceivingPhone(.later)
        let message = try phone.tampered(id: "m1")
        #expect(try phone.receiver.receive(message) == .unopenable)
        try phone.unopened.markTold(["m1"])
        try phone.confirmations.remove(["m1"])

        #expect(try phone.receiver.receive(message) == .unopenable)

        #expect(try phone.confirmations.pending(limit: 200) == ["m1"])
        #expect(try phone.unopened.untold(from: nil).isEmpty)
    }

    /// The sender can make the same message again for the right keys.
    @Test func unopenable_thenACopyThatOpens_isNoLongerUnopened() throws {
        let phone = try ReceivingPhone(.later)
        #expect(try phone.receiver.receive(try phone.tampered(id: "m1")) == .unopenable)

        try phone.expectSaved(try phone.bobWrites("hello", id: "m1"), "hello")

        #expect(try phone.unopened.untold(from: nil).isEmpty)
        #expect(try phone.confirmations.pending(limit: 200) == ["m1"])
    }

    /// Not even the new key that such a message brings is kept.
    @Test func newKeyWithoutReadableContent_isUnopenable_andChangesNothing() throws {
        let phone = try ReceivingPhone(.later)
        let before = try phone.alice.trustState(of: "bob")
        let reinstalledBob = try Install("bob")
        try reinstalledBob.establisher.establishOutbound(
            with: phone.alice.bundle(oneTimePreKey: 1), recipientSub: "alice")
        let message = ReceivedMessage(try reinstalledBob.encrypt("not message content", to: "alice"), id: "m1")

        #expect(try phone.receiver.receive(message) == .unopenable)

        #expect(try phone.alice.trustState(of: "bob") == before)
        #expect(try phone.unopened.untold(from: nil).map(\.messageId) == ["m1"])
    }
}
