import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The real screens in the test host's own scene, told of the new sign-in as `RootView` tells them.
extension SignedInAgainTests {
    /// The app's connection is what ends the sign-in: the server refuses its token and Keycloak its renewal.
    @Test("spec:sign-in-session/signing-in-again-catches-up")
    func signedInAgain_connects_andTheOpenChatShowsTheMissedMessage() async throws {
        let first = AuthTokens.fake(sub: "alice")
        let again = AuthTokens.fake(sub: "alice", name: "again")
        let app = SessionScenario(service: FakeTokenService([.failure(.rejected)]))
        let database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
        let receiver = FakeMessageReceiver(try GRDBMessageRepository(database: database))
        let history = MissedMessagesClient([try .readable("missed", id: "missed", at: 20)], for: again.accessToken)
        let test = try MessagingScenario(
            then: { ScriptedTransport(refusing: [first.accessToken]) }, database: database, receiver: receiver,
            backlog: BacklogSync(
                client: history, receiver: receiver, cursor: try GRDBBacklogCursor(database: database),
                confirmations: FakeHistoryConfirmations(), expiry: FakeExpiryStore(), tokens: app.session),
            tokens: app.session)
        try test.save("old", at: 10)
        let endings = Task { await app.model.observeEndings() }
        await app.model.launch()
        await app.activate(app.lock)
        await app.model.signedIn(first)
        let window = try TestWindow(TestRoot(model: app.model) { test.makeListView(signedInAgain: $0) })
        defer { window.close() }

        try await window.openFirstConversation()
        let field = try await window.shown(UITextField.self)
        field.insertText("an unsent draft")
        test.messaging.enterForeground()
        await waitUntil { app.model.needsSignIn }
        await test.wait { test.connection.nextAttempt != nil }
        #expect(history.fetches.isEmpty)
        let attempts = test.made.count

        await app.model.signedIn(again)
        await test.waitUntilOpen()
        await test.repository.waitUntilAChatReads("missed")

        #expect(test.transports.last?.acceptedTokens == [again.accessToken])
        #expect(test.made.count == attempts + 1)
        #expect(test.transports.allSatisfy { $0.sent.isEmpty })
        #expect(window.first(UITextField.self) === field)
        #expect(field.text == "an unsent draft")
        endings.cancel()
    }

    @Test("spec:sign-in-session/signing-in-again-catches-up")
    func lookupScreen_toldOfTheSignIn_clearsItsError_andKeepsTheHandle() async throws {
        let signIns = SignIns()
        let lookup = StartConversationViewModel(
            lookup: FixedLookup(result: .failure(.unauthorized)), tokens: FakeAccessTokens())
        lookup.handle = "bob"
        await lookup.resolve()
        let window = try TestWindow(LookupRoot(signIns: signIns, lookup: lookup))
        defer { window.close() }

        signIns.count += 1
        await waitUntil { lookup.state == .idle }

        #expect(try await window.shown(UITextField.self).text == "bob")
    }

    /// With no conversations too.
    @Test(arguments: [true, false])
    func listPulledDown_syncs(hasHistory: Bool) async throws {
        let sync = GatedSync()
        let test = try MessagingScenario(backlog: sync)
        if hasHistory { try test.save("old", at: 10) }
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        await test.repository.listReads.wait(for: 1)
        await test.fetch()
        #expect(sync.started.count == 1)

        try await window.pullDown()
        await sync.started.wait(for: 2)
    }
}

@MainActor @Observable
private final class SignIns {
    var count = 0
}

private struct LookupRoot: View {
    let signIns: SignIns
    let lookup: StartConversationViewModel

    var body: some View {
        StartConversationView(model: lookup, signedInAgain: signIns.count, onReady: { _ in })
    }
}

/// Passes the count on as `RootView` does.
private struct TestRoot: View {
    let model: SessionModel
    let screens: (Int) -> ConversationListView

    var body: some View { screens(model.signedInAgainCount) }
}
