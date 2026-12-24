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

        try window.openFirstConversation()
        await screens.transport.attempts.wait(for: 1)
        let field = try #require(window.first(UITextField.self))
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

        #expect(window.first(UITextField.self)?.text == "bob")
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
        let window = try TestWindow(screens.list(signedInAgain: 0))
        defer { window.close() }
        await screens.history.fetches.wait(for: 1)

        try window.pullDown()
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
            client: history, crypto: ReadableCrypto(), repository: repository,
            cursor: try GRDBBacklogCursor(database: EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")),
            mySub: "alice", tokens: app.session)
    }

    func list(signedInAgain: Int) -> ConversationListView {
        ConversationListView(
            lookup: FixedLookup(result: .failure(.notFound)), bundleClient: UnreachableBundleClient(),
            establisher: FixedSessions(exists: true), crypto: ReadableCrypto(), repository: repository,
            mySub: "alice", makeTransport: { transport }, backlogSync: sync, tokens: app.session,
            signedInAgain: signedInAgain)
    }
}

/// Shows a screen in a window of its own.
@MainActor
private struct TestWindow {
    private let window: UIWindow

    init(_ root: some View) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        window.layoutIfNeeded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        window.windowScene = nil
    }

    /// Taps the list's first row.
    func openFirstConversation() throws {
        window.layoutIfNeeded()
        let list = try #require(first(UICollectionView.self))
        list.layoutIfNeeded()
        let row = IndexPath(item: 0, section: 0)
        try #require(list.cellForItem(at: row) != nil)
        list.delegate?.collectionView?(list, didSelectItemAt: row)
    }

    func pullDown() throws {
        window.layoutIfNeeded()
        try #require(first(UIRefreshControl.self)).sendActions(for: .valueChanged)
    }

    func first<V: UIView>(_ type: V.Type) -> V? {
        func search(_ view: UIView) -> V? {
            if let match = view as? V { return match }
            for subview in view.subviews {
                if let match = search(subview) { return match }
            }
            return nil
        }
        return search(window)
    }
}
