import Testing
import Foundation
import GRDB
import OSLog
@testable import Cloak

/// When the database fails, each store either keeps its fallback or, for the registration flag's read,
/// throws; either way the failure is logged (keel-ios:api-and-errors §14.5: no `try?` swallowing) by its
/// SQLite code, never its SQL.
@Suite(.serialized) final class StoreFailureLoggingTests {
    private var paths: [String] = []

    deinit {
        for path in paths { try? FileManager.default.removeItem(atPath: path) }
    }

    private func freshQueue() throws -> DatabaseQueue {
        let path = NSTemporaryDirectory() + "failing-\(UUID().uuidString).sqlite"
        paths.append(path)
        return try EncryptedDatabase.open(path: path, passphrase: "k")
    }

    /// Makes every later read and write of the store fail with "no such table" (GRDB treats use of a
    /// closed connection as a programmer error and traps, so that cannot stand in for a failing disk).
    private func drop(_ table: String, in queue: DatabaseQueue) throws {
        try queue.write { try $0.execute(sql: "DROP TABLE \(table)") }
    }

    /// Messages this process logged under `category` since `start`.
    private func logged(category: String, since start: Date) throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        return try store.getEntries(at: store.position(date: start))
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.subsystem == Log.subsystem && $0.category == category }
            .map(\.composedMessage)
    }

    @Test func backlogCursor_readAndWriteFail_fallBackAndAreLogged() throws {
        let queue = try freshQueue()
        let cursor = try GRDBBacklogCursor(database: queue)
        try drop("backlog_cursor", in: queue)
        let start = Date()

        cursor.advance(to: "c-1")
        #expect(cursor.highWaterMark() == nil)

        let messages = try logged(category: "persistence", since: start)
        #expect(messages.contains { $0.hasPrefix("Backlog cursor write failed sqlite code=") })
        #expect(messages.contains { $0.hasPrefix("Backlog cursor read failed sqlite code=") })
        #expect(!messages.contains { $0.contains("backlog_cursor") })
    }

    @Test func registrationState_readAndWriteFail_readThrowsAndBothAreLogged() throws {
        let queue = try freshQueue()
        let state = try GRDBRegistrationState(database: queue)
        try drop("device_registration", in: queue)
        let start = Date()

        state.markRegistered()
        #expect(throws: DatabaseError.self) { try state.isRegistered() }

        let messages = try logged(category: "persistence", since: start)
        #expect(messages.contains { $0.hasPrefix("Registration flag write failed sqlite code=") })
        #expect(messages.contains { $0.hasPrefix("Registration flag read failed sqlite code=") })
        #expect(!messages.contains { $0.contains("device_registration") })
    }

    @Test func deviceKeyVault_loadFails_readsAsNoIdentityAndIsLogged() throws {
        // No key store was ever created here, so the identity table does not exist.
        let vault = GRDBDeviceKeyVault(database: try freshQueue())
        let start = Date()

        #expect(vault.hasIdentity() == false)

        let messages = try logged(category: "encryption", since: start)
        #expect(messages.contains { $0.hasPrefix("Identity load failed sqlite code=") })
    }
}
