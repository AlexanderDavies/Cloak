import Foundation
import GRDB
import Testing
@testable import Cloak

/// A scenario whose app is still waiting for something when the test returns. Waits keep the app's parts alive, so
/// unless the scenario ends them each test leaves its databases open, until the process may open no more files.
@Suite(.timeLimit(.minutes(1))) @MainActor struct ScenarioReleaseTests {
    @MainActor
    private final class Open {
        private(set) weak var database: DatabaseQueue?
        init(_ database: DatabaseQueue) { self.database = database }
    }

    private func waitUntilClosed(_ databases: [Open]) async {
        while databases.contains(where: { $0.database != nil }), !Task.isCancelled { await Task.yield() }
    }

    @Test(arguments: [true, false])
    func keyChangeQueue_closesEveryPhonesDatabase(isFetching: Bool) async throws {
        func run() async throws -> [Open] {
            let chat = try KeyChangeQueue()
            let first = chat.server.contact
            let second = try chat.bobReinstalls()
            chat.server.holdsFetches = isFetching
            if isFetching {
                try chat.test.add("m1")
                await chat.server.fetches.wait(for: 1)
            } else {
                _ = try await chat.addWithoutReceipt("m1")
            }
            return [chat.alice.database, first.database, second.database].map(Open.init)
        }
        await waitUntilClosed(try await run())
    }

    @Test(arguments: [true, false])
    func outgoingScenario_closesItsDatabase(isWriting: Bool) async throws {
        func run() async throws -> Open {
            let database = try EncryptedDatabase.open(path: ":memory:", passphrase: "test-pass")
            let test = try OutgoingScenario(store: FlakyOutgoingStore(GRDBMessageRepository(database: database)))
            test.link.holds = isWriting
            if isWriting {
                test.queue.connectionOpened()
                try test.add("m1")
                await test.link.writes.wait(for: 1)
            } else {
                _ = try await test.addUnanswered()
            }
            return Open(database)
        }
        await waitUntilClosed([try await run()])
    }

    @Test func messagingScenario_closesItsDatabase() async throws {
        func run() async throws -> Open {
            let test = try MessagingScenario(then: { ScriptedTransport(receipt: nil) })
            await test.open()
            let list = test.openList()
            try test.add("m1")
            await test.transport(0).writes.wait(for: 1)
            withExtendedLifetime(list) {}
            return Open(test.database)
        }
        await waitUntilClosed([try await run()])
    }

    /// Of the graph before a relaunch too.
    @Test func signOutScenario_cleanUp_closesEveryGraphsDatabase() async throws {
        let app = try SignOutScenario()
        var databases = [DatabaseQueue]()
        do {
            defer { app.cleanUp() }
            try await app.signIn("alice")
            databases.append(try app.graph.store.database)
            app.relaunch()
            databases.append(try app.graph.store.database)
        }

        for database in databases {
            #expect(throws: DatabaseError.self) {
                try database.readUnlessClosed { try $0.tableExists("message") }
            }
        }
    }
}
