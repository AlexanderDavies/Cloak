import Foundation
import Testing
@testable import Cloak

/// The text a screen shows for a failure is fixed per failure, never an error's own description: a GRDB error's
/// text carries its SQL and a lookup or transport error's text can carry a handle or a `sub`
/// (keel-ios:api-and-errors §14.2, app/CLAUDE.md "Privacy in the UI").
@Suite(.timeLimit(.minutes(1))) @MainActor struct ErrorTextTests {
    private func expectSafe(_ text: String?, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(text != nil, "The failure must still surface", sourceLocation: sourceLocation)
        let shown = text ?? ""
        #expect(!shown.contains(LeakyError.sql), sourceLocation: sourceLocation)
        #expect(!shown.contains(LeakyError.handle), sourceLocation: sourceLocation)
    }

    @Test func historyReadFailure_loadHistory_showsFixedText() throws {
        let model = try MessagingScenario().makeChat(repository: LeakyRepository())

        model.loadHistory()

        expectSafe(model.error)
    }

    /// A real one, whose text has the statement in it.
    @Test func storeFailure_send_showsFixedText() throws {
        let test = try MessagingScenario()
        let model = test.openChat()
        try test.database.write { try $0.execute(sql: "DROP TABLE message") }

        model.send("hi")

        #expect(model.error == "Your message couldn't be sent.")
    }

    @Test func undecodableCiphertext_receive_showsFixedTextWithoutTheMessageId() async throws {
        let alice = try Install("alice")
        let test = try MessagingScenario(
            database: alice.database, receiver: MessageReceiver(crypto: alice.crypto, mySub: "alice"))
        await test.open()
        let model = test.openChat()

        await test.deliver(MessageEnvelope(
            messageId: "id-\(LeakyError.handle)", toSub: "alice", toDeviceId: 1, fromDeviceId: 1,
            messageType: .normal, conversationId: "c", ciphertext: "%%%", fromSub: "bob"))

        expectSafe(model.unopenedNotice)
    }

    @Test func storeReadFailure_loadList_showsFixedText() throws {
        let model = try MessagingScenario().makeList(repository: LeakyRepository())

        model.load()

        expectSafe(model.error)
    }

    @Test func lookupFailure_resolve_showsFixedText() async {
        let model = StartConversationViewModel(lookup: LeakyLookup(), tokens: FakeAccessTokens())
        model.handle = LeakyError.handle

        await model.resolve()

        guard case .failed(let text) = model.state else {
            Issue.record("Expected .failed, got \(model.state)")
            return
        }
        expectSafe(text)
    }
}

// MARK: - Fakes

/// An error whose description carries what must never reach a screen: SQL and a handle.
private struct LeakyError: LocalizedError {
    static let sql = "SELECT body FROM message"
    static let handle = "bob@example.com"
    var errorDescription: String? { "SQLite error 1: no such table - while executing `\(Self.sql)` for \(Self.handle)" }
}

private struct LeakyRepository: MessageRepository {
    func save(_ message: StoredMessage) throws {}
    func contains(messageId: String) throws -> Bool { false }
    func loadThread(conversationId: String) throws -> [StoredMessage] { throw LeakyError() }
    func latestPerConversation() throws -> [StoredMessage] { throw LeakyError() }
}

private struct LeakyLookup: UserLookupClient {
    func lookup(handle: String, accessToken: String) async throws -> ResolvedRecipient { throw LeakyError() }
}
