import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The real screens in the test host's own scene, told of the new sign-in as `RootView` tells them.
extension SignedInAgainTests {
    /// The chat's own connection is what ends the sign-in: the server refuses its token and Keycloak its renewal.
    @Test("spec:sign-in-session/signing-in-again-catches-up")
    func signedInAgain_fetchesMissedMessages_andReconnectsTheChat() async throws {
        let first = AuthTokens.fake(sub: "alice")
        let again = AuthTokens.fake(sub: "alice", name: "again")
        let app = SessionScenario(service: FakeTokenService([.failure(.rejected)]))
        let screens = try SignedInScreens(app: app, refusing: first, accepting: again)
        let endings = Task { await app.model.observeEndings() }
        await app.model.launch()
        await app.activate(app.lock)
        await app.model.signedIn(first)
        let window = try TestWindow(TestRoot(model: app.model) { screens.list(signedInAgain: $0) })
        defer { window.close() }
        await screens.history.fetches.wait(for: 1)

        try await window.openFirstConversation()
        await screens.transport.attempts.wait(for: 1)
        let field = try await window.shown(UITextField.self)
        field.insertText("an unsent draft")
        await waitUntil { app.model.needsSignIn }
        #expect(screens.transport.acceptedTokens.isEmpty)

        await app.model.signedIn(again)
        await screens.transport.opened.wait(for: 1)
        await screens.repository.waitUntilAChatReads("missed")

        #expect(screens.transport.acceptedTokens == [again.accessToken])
        #expect(screens.transport.attempts.count == 2)
        #expect(screens.transport.sent.isEmpty)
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

    /// The list's error text promises it, so it works with no conversations too.
    @Test(arguments: [true, false])
    func listPulledDown_syncs(hasHistory: Bool) async throws {
        let app = SessionScenario()
        let first = AuthTokens.fake(sub: "alice")
        let nobody = AuthTokens.fake(sub: nil)
        let screens = try SignedInScreens(app: app, refusing: first, accepting: nobody, hasHistory: hasHistory)
        await app.model.launch()
        await app.model.signedIn(first)
        // The list's own follow-up sync stays out of the way, so the second one can only be the pull's.
        let window = try TestWindow(screens.list(signedInAgain: 0, settleDelay: .seconds(3600)))
        defer { window.close() }
        // Read when it appears and after its first sync, which a pull would otherwise join.
        await screens.repository.listReads.wait(for: 2)
        #expect(screens.history.fetches.count == 1)

        try await window.pullDown()
        await screens.history.fetches.wait(for: 2)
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

/// The conversation screens on fakes at the network's edge only: real sync, storage and sign-in session.
@MainActor
private struct SignedInScreens {
    let app: SessionScenario
    let repository: WatchedRepository
    let transport: ScriptedTransport
    let history: MissedMessagesClient
    private let sync: BacklogSync
    private let connections: ChatConnections

    /// - Parameters:
    ///   - first: the token the chat's server refuses.
    ///   - again: the token the missed message is served to.
    init(app: SessionScenario, refusing first: AuthTokens, accepting again: AuthTokens,
         hasHistory: Bool = true) throws {
        self.app = app
        repository = try WatchedRepository()
        if hasHistory {
            try repository.save(StoredMessage(
                messageId: "old", conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob",
                isMine: false, sentAt: Date(timeIntervalSince1970: 10), body: "old", status: .sent))
        }
        transport = ScriptedTransport(refusing: [first.accessToken])
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 20), text: "missed").serialized()
        history = MissedMessagesClient([BacklogMessage(
            messageId: "missed", fromSub: "bob", fromDeviceId: 1, toDeviceId: 1, messageType: .normal,
            conversationId: "c", ciphertext: content.base64EncodedString(), cursor: "1")], for: again.accessToken)
        sync = BacklogSync(
            client: history, receiver: FakeMessageReceiver(repository),
            cursor: try GRDBBacklogCursor(database: EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")),
            confirmations: FakeHistoryConfirmations(), expiry: FakeExpiryStore(), tokens: app.session)
        connections = ChatConnections(
            services: ChatConnection.Services(
                mySub: "alice", myDeviceId: 1, repository: repository, bundleClient: UnreachableBundleClient(),
                establisher: FixedSessions(exists: true), crypto: ReadableCrypto(), tokens: app.session,
                background: FakeBackgroundTime()),
            clock: ManualClock(),
            makeTransport: { [transport] in transport })
    }

    func list(
        signedInAgain: Int, settleDelay: Duration = ConversationListViewModel.settleDelay
    ) -> ConversationListView {
        ConversationListView(
            lookup: FixedLookup(result: .failure(.notFound)), connections: connections,
            receiver: FakeMessageReceiver(repository), keyChangeLog: NoKeyChanges(), repository: repository,
            mySub: "alice", backlogSync: sync, unopened: FakeUnopenedMessages(),
            tokens: app.session, signedInAgain: signedInAgain, signOut: {}, settleDelay: settleDelay)
    }
}
