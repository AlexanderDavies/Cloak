import Foundation
import LibSignalClient
import Testing
@testable import Cloak

/// Work still running for the old account when it signs out. The suite itself is in `SignOutFlowTests.swift`; these are
/// apart to keep it within the length limit.
extension SignOutFlowTests {
    @Test("spec:sign-in-session/late-work-cannot-reach-the-next-account")
    func lateWork_isNotStored() async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        let old = try app.graph
        try app.saveMessage()
        old.store.backlogCursor.advance(to: "alice's")
        let keys = try #require(old.messaging?.keyChangeLog as? SignalKeyStore)
        let carol = try ProtocolAddress(name: "carol", deviceId: 1)

        try await old.signOut()
        try await app.signIn("bob")

        #expect(throws: (any Error).self) { try old.messages.save(.fromCarol("late", id: "late")) }
        old.store.backlogCursor.advance(to: "late")
        #expect(throws: (any Error).self) {
            try keys.saveIdentity(IdentityKeyPair.generate().identityKey, for: carol, context: NullContext())
        }
        await old.session.begin(.fake(sub: "alice", name: "late"))
        expectNothingReadable(in: old.store, keys: keys, about: carol)

        let new = try app.graph
        #expect(try new.messages.latestPerConversation().isEmpty)
        #expect(new.store.backlogCursor.highWaterMark() == nil)
        let newKeys = try #require(new.messaging?.keyChangeLog as? SignalKeyStore)
        #expect(try newKeys.identity(for: carol, context: NullContext()) == nil)
        #expect(app.signIns.saved?.subject == "bob")
    }

    /// Every kind of store fails, or gives its fallback, and none crashes.
    private func expectNothingReadable(in store: LocalStore, keys: SignalKeyStore, about contact: ProtocolAddress) {
        #expect(throws: (any Error).self) { try store.messages.latestPerConversation() }
        #expect(throws: (any Error).self) { try store.messages.loadThread(conversationId: "conversation") }
        #expect(throws: (any Error).self) { try store.messages.contains(messageId: "m1") }
        #expect(store.backlogCursor.highWaterMark() == nil)
        #expect(store.backlogCursor.isToldAboutEarlierMessages())
        #expect(throws: (any Error).self) { try keys.identity(for: contact, context: NullContext()) }
        #expect(throws: (any Error).self) { try keys.loadSession(for: contact, context: NullContext()) }
        #expect(throws: (any Error).self) { try keys.loadPreKey(id: 1, context: NullContext()) }
        #expect(throws: (any Error).self) { try keys.changes(peerSub: contact.name) }
        #expect(throws: (any Error).self) { try GRDBDeviceKeyVault(database: store.database).storedKeys() }
        #expect(throws: (any Error).self) { try store.owners.owner() }
        #expect(throws: (any Error).self) { try store.registration.isRegistered() }
    }

    /// With no message, the sync goes on to its flag and its cursor.
    @Test("spec:sign-in-session/late-work-cannot-reach-the-next-account", arguments: [true, false])
    func backlogFetchedAfterSignOut_isNotStored(hasMessage: Bool) async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        let old = try app.graph
        let message = BacklogMessage(
            messageId: "late", fromSub: "carol", fromDeviceId: 1, toDeviceId: 1, messageType: .normal,
            conversationId: "conversation", ciphertext: "bGF0ZQ==", cursor: "late")
        let keys = try #require(old.messaging?.keyChangeLog as? SignalKeyStore)
        let crypto = MessageCrypto(store: keys, localAddress: try ProtocolAddress(name: "alice", deviceId: 1))
        let client = HeldHistoryClient(BacklogPage(
            messages: hasMessage ? [message] : [], hasMore: false, hasMessagesForEarlierKeys: true))
        let sync = BacklogSync(
            client: client, receiver: MessageReceiver(crypto: crypto, mySub: "alice"),
            cursor: old.store.backlogCursor, confirmations: old.store.confirmations, expiry: FakeExpiryStore(),
            tokens: old.session)
        let syncing = Task { await sync.sync() }
        await client.fetches.wait(for: 1)

        try await old.signOut()
        try await app.signIn("bob")
        client.release()
        let result = await syncing.value

        #expect(result == BacklogSyncResult(
            outcome: hasMessage ? .blocked : .completed, explainsEarlierMessages: false))
        #expect(throws: (any Error).self) { try old.messages.contains(messageId: "late") }
        let new = try app.graph
        #expect(try new.messages.latestPerConversation().isEmpty)
        #expect(new.store.backlogCursor.highWaterMark() == nil)
        #expect(!new.store.backlogCursor.isToldAboutEarlierMessages())
    }
}

/// Holds the fetch until ``release()``, then answers with `page`.
@MainActor
private final class HeldHistoryClient: MessageHistoryClient {
    let fetches = EventCount()
    private let page: BacklogPage
    private var held: CheckedContinuation<Void, Never>?

    init(_ page: BacklogPage) { self.page = page }

    func fetchHistory(cursor: String?, limit: Int, accessToken: String) async throws -> BacklogPage {
        await withCheckedContinuation { continuation in
            held = continuation
            fetches.record()
        }
        return page
    }

    func release() {
        held?.resume()
        held = nil
    }
}
