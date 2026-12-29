import Foundation
@testable import Cloak

/// Alice's queue to Bob, with real libsignal stores for both and a server that knows Bob's current keys. They have
/// chatted before, so Alice has a session.
@MainActor
final class KeyChangeQueue {
    let alice: Install
    let server: ContactServer
    let sessions: WatchedSessions
    let test: OutgoingScenario

    init() throws {
        let bob: Install
        (alice, bob) = try Install.chattingPair()
        let server = ContactServer(contact: bob)
        self.server = server
        sessions = WatchedSessions(alice.establisher)
        test = try OutgoingScenario(
            store: FlakyOutgoingStore(GRDBMessageRepository(database: alice.database)),
            keys: OutgoingScenario.Keys(crypto: alice.crypto, bundles: server, sessions: sessions))
        test.link.answer = { server.receive($0) }
        test.queue.connectionOpened()
    }

    deinit { Task { @MainActor [server] in server.releaseFetch() } }

    /// Bob gets new keys, registered with the server.
    @discardableResult
    func bobReinstalls() throws -> Install {
        let bob = try Install("bob")
        server.contact = bob
        return bob
    }

    /// Adds a message whose receipt is withheld, and returns once it waits for that.
    func addWithoutReceipt(_ text: String) async throws -> String {
        server.withholdsReceipts = true
        let id = try test.add(text)
        await test.waitUntilAsleep()
        server.withholdsReceipts = false
        return id
    }

    func giveReceipts() {
        let given = server.withheld
        server.withheld = []
        given.forEach { test.queue.handle($0) }
    }
}
