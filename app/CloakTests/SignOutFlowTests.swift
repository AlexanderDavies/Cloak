import Foundation
import Testing
@testable import Cloak

/// Signing out of the whole app, and what the next launch or the next account then finds. ``SignOutTests`` covers the
/// steps on their own.
@Suite(.timeLimit(.minutes(1))) @MainActor struct SignOutFlowTests {
    /// Where a sign-out can be cut short, once the database key is gone.
    enum Stop: CaseIterable { case afterTheKey, afterTheSignIn, afterClosingTheDatabase }

    @Test("spec:sign-in-session/confirmed-sign-out-deletes-everything")
    func signOut_deletesDatabaseKeyAndSignIn_andShowsSignIn() async throws {
        try await checkEverythingIsDeleted(end: .success(()))
    }

    @Test("spec:sign-in-session/offline-sign-out-still-deletes-everything")
    func offlineSignOut_deletesEverything() async throws {
        try await checkEverythingIsDeleted(end: .failure(.offline))
    }

    private func checkEverythingIsDeleted(end: Result<Void, RenewalError>) async throws {
        let app = try SignOutScenario(end: end)
        defer { app.cleanUp() }
        try await app.signIn("alice")
        try app.saveMessage()
        #expect(app.signIns.saved != nil)
        let oldKey = try #require(try app.databaseKey())
        let old = try app.graph

        try await old.signOut()

        #expect(app.startup.generation == 1)
        #expect(try app.graph !== old)
        try await expectFreshStart(app)
        #expect(try #require(try app.databaseKey()) != oldKey)

        app.relaunch()
        try await expectFreshStart(app)
    }

    /// The sign-in screen, with no message on it, over an empty store.
    private func expectFreshStart(_ app: SignOutScenario) async throws {
        let graph = try await app.graphShowingSignIn()
        #expect(graph.model.notice == nil)
        #expect(try graph.messages.latestPerConversation().isEmpty)
        #expect(try graph.store.owners.owner() == nil)
        #expect(app.signIns.saved == nil)
    }

    @Test("spec:sign-in-session/failed-deletion-keeps-the-user-signed-in")
    func undeletableKey_keepsEverything_andThrows() async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        try app.saveMessage()
        let graph = try app.graph
        app.refuseKeyDeletion(true)

        await #expect(throws: KeychainSecret.KeychainError.self) { try await graph.signOut() }

        #expect(app.startup.generation == 0)
        #expect(try app.graph === graph)
        #expect(try graph.messages.latestPerConversation().map(\.body) == ["a secret"])
        #expect(try graph.store.owners.owner() == "alice")
        #expect(app.signIns.saved?.subject == "alice")
        #expect(graph.model.stage == .ready(sub: "alice"))
        await #expect(throws: Never.self) { try await graph.session.token() }

        app.refuseKeyDeletion(false)
        try await graph.signOut()

        #expect(app.startup.generation == 1)
        try await expectFreshStart(app)
    }

    @Test("spec:sign-in-session/interrupted-sign-out-finishes-at-the-next-launch", arguments: Stop.allCases)
    func stoppedPartWay_nextLaunchFinishes(stop: Stop) async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        try app.saveMessage()

        try EncryptedDatabase.deleteKey(in: app.location)
        if stop != .afterTheKey { try app.signIns.delete() }
        if stop == .afterClosingTheDatabase { try app.graph.store.database.close() }
        let file = app.location.directory.appendingPathComponent("cloak.sqlite")
        #expect(FileManager.default.fileExists(atPath: file.path))
        app.relaunch()

        try await expectFreshStart(app)
    }

    @Test func undeletableFiles_showStorageError_andRelaunchFinishes() async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        try app.saveMessage()
        let path = app.location.directory.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
        // Before the clean-up above, which needs it.
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }

        try await app.graph.signOut()

        guard case .failure(.storage) = app.startup.outcome else {
            Issue.record("expected the storage error")
            return
        }
        #expect(app.startup.generation == 1)
        #expect(app.signIns.saved == nil)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        app.relaunch()
        try await expectFreshStart(app)
    }

    @Test("spec:sign-in-session/another-account-can-sign-in-after-sign-out")
    func anotherAccount_startsWithNothing() async throws {
        try await checkStartsAfresh(as: "bob")
    }

    @Test("spec:sign-in-session/same-account-starts-afresh")
    func sameAccount_getsNewKeys_andAnEmptyList() async throws {
        try await checkStartsAfresh(as: "alice")
    }

    private func checkStartsAfresh(as sub: String) async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        try app.saveMessage()
        let oldIdentity = try app.identityKey()

        try await app.graph.signOut()
        try await app.signIn(sub)

        #expect(try app.graph.store.owners.owner() == sub)
        #expect(try app.graph.messages.latestPerConversation().isEmpty)
        #expect(try app.identityKey() != oldIdentity)
    }

    @Test("spec:message-history/earlier-messages-are-explained-once")
    func afterSignOut_earlierMessagesAreExplainedOnceMore() async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        #expect(await explainsEarlierMessages(try app.graph))
        #expect(await !explainsEarlierMessages(try app.graph))

        try await app.graph.signOut()
        try await app.signIn("alice")

        #expect(await explainsEarlierMessages(try app.graph))
        #expect(await !explainsEarlierMessages(try app.graph))
    }

    /// Syncs a backlog that reports messages for earlier keys.
    private func explainsEarlierMessages(_ graph: AppGraph) async -> Bool {
        let page = BacklogPage(messages: [], hasMore: false, hasMessagesForEarlierKeys: true)
        let sync = BacklogSync(
            client: FakeMessageHistoryClient(pages: [page]), crypto: FakeMessageCrypto(decryptResult: Data()),
            repository: graph.messages, cursor: graph.store.backlogCursor, mySub: "alice", tokens: FakeAccessTokens())
        return await sync.sync().explainsEarlierMessages
    }

    @Test func secondRun_erasesNothing() async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        let old = try app.graph
        try await old.signOut()
        try await app.signIn("bob")
        let key = try app.databaseKey()

        try await old.signOut()

        #expect(app.startup.generation == 1)
        #expect(try app.databaseKey() == key)
        #expect(try app.graph.store.owners.owner() == "bob")
        #expect(app.signIns.saved?.subject == "bob")
    }

    /// The second must not start the next graph while the first is still deleting.
    @Test func signOutTwiceAtOnce_startsAfreshOnce() async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        let old = try app.graph

        async let first: Void = old.signOut()
        async let second: Void = old.signOut()
        _ = try await (first, second)

        #expect(app.startup.generation == 1)
        try await app.signIn("bob")
        app.relaunch()
        #expect(try app.graph.store.owners.owner() == "bob")
    }

    @Test func signOut_emptiesTheWebCacheAndCookies() async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        let url = try #require(URL(string: "https://id.example.com/realms/cloak"))
        let request = URLRequest(url: url)
        app.webCache.storeCachedResponse(
            CachedURLResponse(
                response: URLResponse(url: url, mimeType: nil, expectedContentLength: 1, textEncodingName: nil),
                data: Data("x".utf8)),
            for: request)
        app.cookies.setCookie(try #require(HTTPCookie(properties: [
            .name: "session", .value: "x", .domain: "id.example.com", .path: "/"])))
        try #require(app.webCache.cachedResponse(for: request) != nil)
        try #require(app.cookies.cookies?.count == 1)

        try await app.graph.signOut()

        #expect(app.webCache.cachedResponse(for: request) == nil)
        #expect(app.cookies.cookies?.isEmpty == true)
    }

    @Test func signOut_logsNothingPrivate() async throws {
        /// No other test uses it, so its line in the log can only be this sign-out's.
        struct SignOutNotEndedError: Error {}
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        await app.service.failEnds(with: SignOutNotEndedError())
        let sub = "sub-\(UUID().uuidString)"
        let text = "text-\(UUID().uuidString)"
        try await app.signIn(sub)
        try app.saveMessage(text)
        let tokens = try #require(app.signIns.saved)
        let start = Date()

        try await app.graph.signOut()
        // Keycloak is told in a task of its own, whose failure is the last line.
        var messages: [String] = []
        while !messages.contains("Signed-out sign-in not ended type=SignOutNotEndedError") {
            try Task.checkCancellation()
            await Task.yield()
            messages = try logged(since: start)
        }

        for secret in [sub, text, tokens.accessToken, tokens.refreshToken] {
            #expect(!messages.contains { $0.contains(secret) })
        }
    }

    /// Whatever kept it alive could still act for the account that has gone.
    @Test func signOut_releasesTheOldGraph() async throws {
        let app = try SignOutScenario()
        defer { app.cleanUp() }
        try await app.signIn("alice")
        weak var graph: AppGraph?
        weak var model: SessionModel?
        func signOut() async throws {
            let old = try app.graph
            graph = old
            model = old.model
            try await old.signOut()
        }

        try await signOut()
        // The model's own task ends in a later turn, once the session's stream has finished.
        for _ in 0..<1000 where model != nil { await Task.yield() }

        #expect(graph == nil)
        #expect(model == nil)
    }
}
