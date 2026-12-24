import Foundation
import GRDB
import LibSignalClient
import Testing
@testable import Cloak

/// A contact who reinstalls Cloak has new keys. These tests use real libsignal stores for both people; "reinstalled"
/// is a new store under the same `sub`.
@Suite struct KeyChangeTrustTests {
    private static let noticedAt = Date(timeIntervalSince1970: 1_766_600_000)

    // MARK: - Receiving

    @Test("spec:messaging/message-from-a-reinstalled-contact-opens")
    func messageFromReinstalledContact_opens() throws {
        let (alice, _) = try chattingPair()
        let reinstalledBob = try Install("bob")

        try reinstalledBob.establisher.establishOutbound(with: alice.bundle(oneTimePreKey: 1), recipientSub: "alice")
        let message = try reinstalledBob.encrypt("new phone", to: "alice")

        #expect(try alice.decrypt(message, from: "bob") == "new phone")
        #expect(try alice.storedKey(of: "bob") == reinstalledBob.identityKey)
        let change = try #require(try alice.store.changes(peerSub: "bob").first)
        #expect(try alice.store.changes(peerSub: "bob").count == 1)
        #expect(change.peerSub == "bob")
        #expect(change.noticedAt == Self.noticedAt)
        #expect(change.id == change.id.lowercased())
        #expect(UUID(uuidString: change.id) != nil)
    }

    @Test("spec:messaging/reply-uses-the-new-session")
    func replyAfterTheChange_opensForTheContact() throws {
        let (alice, _) = try chattingPair()
        let reinstalledBob = try Install("bob")
        try reinstalledBob.establisher.establishOutbound(with: alice.bundle(oneTimePreKey: 1), recipientSub: "alice")
        _ = try alice.decrypt(try reinstalledBob.encrypt("new phone", to: "alice"), from: "bob")

        let reply = try alice.encrypt("welcome back", to: "bob")

        #expect(reply.recipientIdentityKey == reinstalledBob.identityKey)
        #expect(try reinstalledBob.decrypt(reply, from: "alice") == "welcome back")
    }

    @Test func bothReinstalled_canStillTalk() throws {
        let (alice, _) = try chattingPair()
        let reinstalledBob = try Install("bob")
        try alice.establisher.replaceSession(with: reinstalledBob.bundle(), recipientSub: "bob")
        _ = try reinstalledBob.decrypt(try alice.encrypt("still me", to: "bob"), from: "alice")

        let reinstalledAlice = try Install("alice")
        try reinstalledAlice.establisher.establishOutbound(
            with: reinstalledBob.bundle(oneTimePreKey: 1), recipientSub: "bob")
        let message = try reinstalledAlice.encrypt("me too", to: "bob")

        #expect(try reinstalledBob.decrypt(message, from: "alice") == "me too")
        #expect(try reinstalledAlice.decrypt(try reinstalledBob.encrypt("hi", to: "alice"), from: "bob") == "hi")
        #expect(try reinstalledBob.store.changes(peerSub: "alice").count == 1)
        #expect(try reinstalledAlice.store.changes(peerSub: "bob").isEmpty)
    }

    /// The message parses and names a new identity, but its inner MAC is wrong.
    @Test func corruptedMessageWithANewKey_changesNothing() throws {
        let (alice, _) = try chattingPair()
        let before = try alice.trustState(of: "bob")
        let reinstalledBob = try Install("bob")
        try reinstalledBob.establisher.establishOutbound(with: alice.bundle(oneTimePreKey: 1), recipientSub: "alice")
        let message = try reinstalledBob.encrypt("new phone", to: "alice")
        var corrupted = message.ciphertext
        let inner = try PreKeySignalMessage(bytes: corrupted).signalMessage.serialize()
        let mac = try #require(corrupted.range(of: inner)).upperBound - 1
        corrupted[mac] ^= 0xFF
        #expect(try PreKeySignalMessage(bytes: corrupted).identityKey.serialize() == reinstalledBob.identityKey)

        #expect(throws: SignalError.self) {
            try alice.crypto.decrypt(corrupted, type: .preKey, from: "bob", deviceId: 1)
        }

        #expect(try alice.trustState(of: "bob") == before)
        #expect(try alice.decrypt(message, from: "bob") == "new phone")
    }

    // MARK: - Replacing a session

    @Test func replaceSession_afterAChange_encryptsForTheNewKey() throws {
        let (alice, bob) = try chattingPair()
        #expect(try alice.encrypt("before", to: "bob").recipientIdentityKey == bob.identityKey)
        let reinstalledBob = try Install("bob")

        try alice.establisher.replaceSession(with: reinstalledBob.bundle(), recipientSub: "bob")
        let message = try alice.encrypt("after", to: "bob")

        #expect(message.recipientIdentityKey == reinstalledBob.identityKey)
        #expect(message.recipientIdentityKey.count == 33)
        #expect(try reinstalledBob.decrypt(message, from: "alice") == "after")
        #expect(try alice.store.changes(peerSub: "bob").map(\.noticedAt) == [Self.noticedAt])
    }

    @Test func replaceSession_withTheStoredKey_startsANewSessionAndRecordsNoChange() throws {
        let (alice, bob) = try chattingPair()

        try alice.establisher.replaceSession(with: bob.bundle(oneTimePreKey: 1), recipientSub: "bob")
        let message = try alice.encrypt("fresh session", to: "bob")

        #expect(message.type == .preKey)
        #expect(try bob.decrypt(message, from: "alice") == "fresh session")
        #expect(try alice.store.changes(peerSub: "bob").isEmpty)
    }

    /// The old session is archived in the new record, not lost.
    @Test func replaceSession_messageSentOnTheOldSession_stillOpens() throws {
        let (alice, bob) = try chattingPair()
        let late = try bob.encrypt("sent before I reinstalled", to: "alice")

        try alice.establisher.replaceSession(with: Install("bob").bundle(), recipientSub: "bob")

        #expect(try alice.decrypt(late, from: "bob") == "sent before I reinstalled")
    }

    @Test("spec:messaging/forged-new-keys-are-not-trusted", arguments: ForgedSignature.allCases)
    func forgedBundle_throws_andKeepsKeyAndSession(forged: ForgedSignature) throws {
        let (alice, bob) = try chattingPair()
        let before = try alice.trustState(of: "bob")
        let bundle = try Install("bob").bundle(forging: forged)

        #expect(performing: {
            try alice.establisher.replaceSession(with: bundle, recipientSub: "bob")
        }, throws: { error in
            if case SignalError.invalidSignature = error { return true }
            return false
        })

        #expect(try alice.trustState(of: "bob") == before)
        #expect(try bob.decrypt(try alice.encrypt("still works", to: "bob"), from: "alice") == "still works")
    }

    @Test func replaceSession_whenTheSessionCannotBeSaved_keepsKeyAndRecordsNoChange() throws {
        let (alice, _) = try chattingPair()
        let before = try alice.trustState(of: "bob")
        let bundle = try Install("bob").bundle()
        try alice.database.write {
            try $0.execute(sql: """
                CREATE TRIGGER refuse_session BEFORE INSERT ON session BEGIN SELECT RAISE(ABORT, 'refused'); END
                """)
        }

        #expect(throws: DatabaseError.self) {
            try alice.establisher.replaceSession(with: bundle, recipientSub: "bob")
        }

        #expect(try alice.trustState(of: "bob") == before)
    }

    // MARK: - Sending still needs the stored key

    /// Pins that libsignal checks a bundle's identity as `.sending`.
    @Test func establishOutbound_withAChangedKey_isStillRefused() throws {
        let (alice, _) = try chattingPair()
        let before = try alice.trustState(of: "bob")
        let bundle = try Install("bob").bundle()

        #expect(throws: IdentityKeyMismatchError.self) {
            try alice.establisher.establishOutbound(with: bundle, recipientSub: "bob")
        }

        #expect(try alice.trustState(of: "bob") == before)
    }

    /// Pins that libsignal compares the session's own identity key with the stored one, so the stored key read after
    /// an encryption is the key the message was made for.
    @Test func encrypt_whenTheStoredKeyIsNotTheSessionsKey_isRefused() throws {
        let (alice, _) = try chattingPair()
        try alice.storeStrayKey(for: "bob")

        #expect(throws: IdentityKeyMismatchError.self) { try alice.encrypt("hello", to: "bob") }
    }

    /// Until a contact has a reply, each of their messages repeats their identity key outside what the message
    /// authenticates, so whoever carries it can swap that key.
    @Test func swappedKeyInARepeatedPreKeyMessage_opens_andReplaceSessionRestoresSending() throws {
        let alice = try Install("alice")
        let bob = try Install("bob")
        try bob.establisher.establishOutbound(with: alice.bundle(), recipientSub: "alice")
        _ = try alice.decrypt(try bob.encrypt("hello", to: "alice"), from: "bob")
        let repeated = try bob.encrypt("are you there?", to: "alice")
        #expect(repeated.type == .preKey)
        let swappedKey = IdentityKeyPair.generate().identityKey.serialize()
        var swapped = repeated.ciphertext
        swapped.replaceSubrange(try #require(swapped.range(of: bob.identityKey)), with: swappedKey)

        let opened = try alice.crypto.decrypt(swapped, type: .preKey, from: "bob", deviceId: 1)

        #expect(String(bytes: opened, encoding: .utf8) == "are you there?")
        #expect(try alice.storedKey(of: "bob") == swappedKey)
        #expect(try alice.store.changes(peerSub: "bob").count == 1)
        #expect(throws: IdentityKeyMismatchError.self) { try alice.encrypt("yes", to: "bob") }

        try alice.establisher.replaceSession(with: bob.bundle(), recipientSub: "bob")

        let reply = try alice.encrypt("yes", to: "bob")
        #expect(reply.recipientIdentityKey == bob.identityKey)
        #expect(try bob.decrypt(reply, from: "alice") == "yes")
        #expect(try alice.store.changes(peerSub: "bob").count == 1)
    }

    // MARK: - One change, one notice

    @Test("spec:messaging/first-keys-show-no-notice")
    func firstKey_recordsNoChange() throws {
        let (alice, bob) = try chattingPair()

        #expect(try alice.storedKey(of: "bob") == bob.identityKey)
        #expect(try bob.storedKey(of: "alice") == alice.identityKey)
        #expect(try alice.store.changes(peerSub: "bob").isEmpty)
        #expect(try bob.store.changes(peerSub: "alice").isEmpty)
    }

    @Test("spec:messaging/one-change-shows-one-notice")
    func lateMessageWithTheOldKey_recordsNoFurtherChange() throws {
        let (alice, bob) = try chattingPair()
        let late = try bob.encrypt("late", to: "alice")
        let reinstalledBob = try Install("bob")
        try reinstalledBob.establisher.establishOutbound(with: alice.bundle(oneTimePreKey: 1), recipientSub: "alice")
        _ = try alice.decrypt(try reinstalledBob.encrypt("new phone", to: "alice"), from: "bob")
        let recorded = try alice.store.changes(peerSub: "bob")
        #expect(recorded.count == 1)

        #expect(try alice.decrypt(late, from: "bob") == "late")
        #expect(try alice.storedKey(of: "bob") == bob.identityKey)  // the late message brought the old key back
        #expect(try alice.store.changes(peerSub: "bob") == recorded)

        try alice.establisher.replaceSession(with: reinstalledBob.bundle(), recipientSub: "bob")
        #expect(try alice.storedKey(of: "bob") == reinstalledBob.identityKey)
        #expect(try alice.store.changes(peerSub: "bob") == recorded)
    }

    @Test func existingInstall_countsStoredKeysAsSeen() throws {
        let database = try Install.openDatabase()
        let keptKey = IdentityKeyPair.generate().identityKey
        try database.write {
            try $0.execute(sql: "CREATE TABLE peer_identity(name TEXT PRIMARY KEY, key BLOB NOT NULL)")
            try $0.execute(
                sql: "INSERT INTO peer_identity(name, key) VALUES ('bob', ?)", arguments: [keptKey.serialize()])
        }
        let store = try SignalKeyStore(database: database, identity: .generate(), registrationId: 1)
        #expect(try store.changes(peerSub: "bob").isEmpty)

        let bob = try ProtocolAddress(name: "bob", deviceId: 1)
        _ = try store.saveIdentity(IdentityKeyPair.generate().identityKey, for: bob, context: NullContext())
        #expect(try store.changes(peerSub: "bob").count == 1)
        _ = try store.saveIdentity(keptKey, for: bob, context: NullContext())
        #expect(try store.changes(peerSub: "bob").count == 1)
    }

    @Test func severalChanges_areReadOldestFirst_perContact_afterReopening() throws {
        let database = try Install.openDatabase()
        let bob = try ProtocolAddress(name: "bob", deviceId: 1)
        let carol = try ProtocolAddress(name: "carol", deviceId: 1)
        for seconds in [100.0, 200.0, 300.0] {
            let store = try SignalKeyStore(
                database: database, identity: .generate(), registrationId: 1,
                now: { Date(timeIntervalSince1970: seconds) })
            for address in [bob, carol] where address == bob || seconds < 300 {
                _ = try store.saveIdentity(IdentityKeyPair.generate().identityKey, for: address, context: NullContext())
            }
        }

        let reopened: any KeyChangeReading = try SignalKeyStore(
            database: database, identity: .generate(), registrationId: 1)

        #expect(try reopened.changes(peerSub: "bob").map(\.noticedAt.timeIntervalSince1970) == [200, 300])
        #expect(try reopened.changes(peerSub: "carol").map(\.noticedAt.timeIntervalSince1970) == [200])
    }

    // MARK: - Helpers

    private func chattingPair() throws -> (alice: Install, bob: Install) {
        try Install.chattingPair(now: Self.noticedAt)
    }
}
