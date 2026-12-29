import Foundation
import Testing
@testable import Cloak

/// The app's graph as it comes to the front and leaves it. Its attempts to connect get no answer.
@Suite(.timeLimit(.minutes(1))) @MainActor struct AppGraphLifecycleTests {
    /// Signed in, with the app in front or not.
    private func signedIn(inFront: Bool) async throws -> SignOutScenario {
        let app = try SignOutScenario()
        if inFront { try app.graph.enterForeground() }
        try await app.signIn("alice")
        return app
    }

    @Test func setUpInFront_connectsAtOnce() async throws {
        let app = try await signedIn(inFront: true)
        defer { app.cleanUp() }

        await app.line.made.wait(for: 1)

        #expect(app.line.made.count == 1)
    }

    @Test func notInFront_connectsOnlyOnComingToTheFront() async throws {
        let app = try await signedIn(inFront: false)
        defer { app.cleanUp() }
        for _ in 0..<100 { await Task.yield() }
        #expect(app.line.made.isEmpty)

        try app.graph.enterForeground()
        await app.line.made.wait(for: 1)
    }

    @Test func leftAndBack_connectsAnew() async throws {
        let app = try await signedIn(inFront: true)
        defer { app.cleanUp() }
        await app.line.made.wait(for: 1)

        try app.graph.enterBackground()
        await app.line.used[0].disconnects.wait(for: 1)
        for _ in 0..<100 { await Task.yield() }
        #expect(app.line.made.count == 1)

        try app.graph.enterForeground()
        await app.line.made.wait(for: 2)
    }

    /// The background work starts after the return.
    @Test func leftAndBackAtOnce_keepsTheConnection() async throws {
        let app = try await signedIn(inFront: true)
        defer { app.cleanUp() }
        await app.line.made.wait(for: 1)

        try app.graph.enterBackground()
        try app.graph.enterForeground()
        for _ in 0..<1000 { await Task.yield() }

        #expect(app.line.made.count == 1)
        #expect(app.line.used[0].disconnects.isEmpty)
    }

    @Test func secondSignIn_getsNewParts_andTheEndedOnesStayEnded() async throws {
        let app = try await signedIn(inFront: true)
        defer { app.cleanUp() }
        await app.line.made.wait(for: 1)
        let old = try app.graph
        let ended = try #require(old.messaging?.messaging)

        try await old.signOut()
        old.enterForeground()
        ended.signedInAgain()
        for _ in 0..<100 { await Task.yield() }
        #expect(app.line.made.count == 1)

        try app.graph.enterForeground()
        try await app.signIn("bob")
        await app.line.made.wait(for: 2)
        #expect(try app.graph.messaging?.messaging !== ended)
        #expect(try app.graph.messaging?.mySub == "bob")
    }
}
