import Testing
import Foundation
import GRDB
import Security
import UIKit
@testable import Cloak

@Suite struct EncryptedDatabaseTests {

    // MARK: - EncryptedDatabase.open round-trip (proves SQLCipher wiring)

    @Test("spec:device-keys/encrypted-store-round-trips")
    func opensEncryptedDb_andRoundTrips() throws {
        let path = NSTemporaryDirectory() + "cloak-test-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let queue = try EncryptedDatabase.open(path: path, passphrase: "test-passphrase")
        try queue.write { try $0.execute(sql: "CREATE TABLE msg(val TEXT)")
                          try $0.execute(sql: "INSERT INTO msg VALUES ('hi')") }
        let result = try queue.read { try String.fetchOne($0, sql: "SELECT val FROM msg") }
        #expect(result == "hi")
    }

    // MARK: - KeychainSecret — fetch-or-create is idempotent

    @Test func keychainSecret_loadOrCreate_isIdempotent() throws {
        let account = "cloak.test.\(UUID().uuidString)"
        defer { try? KeychainSecret.delete(account: account) }
        let first = try KeychainSecret.loadOrCreate(account: account)
        let second = try KeychainSecret.loadOrCreate(account: account)
        #expect(first == second)
        #expect(!first.isEmpty)
    }

    @Test func keychainSecret_producesDistinctSecretsForDistinctAccounts() throws {
        let accountA = "cloak.test.a.\(UUID().uuidString)"
        let accountB = "cloak.test.b.\(UUID().uuidString)"
        defer {
            try? KeychainSecret.delete(account: accountA)
            try? KeychainSecret.delete(account: accountB)
        }
        let secretA = try KeychainSecret.loadOrCreate(account: accountA)
        let secretB = try KeychainSecret.loadOrCreate(account: accountB)
        #expect(secretA != secretB)
    }

    // MARK: - EncryptedDatabase.open(in:), a database and its key

    @Test func standardLocation_isApplicationSupportAndTheDatabaseKeyAccount() throws {
        let location = try DatabaseLocation.standard()

        #expect(location.directory.standardizedFileURL == URL.applicationSupportDirectory.standardizedFileURL)
        #expect(location.keyAccount == "cloak.db.key")
    }

    @Test("spec:onboarding/database-without-its-key-is-replaced")
    func fileWithoutKey_isReplacedByAnEmptyDatabase() throws {
        try withTemporaryLocation { location in
            let first = try EncryptedDatabase.open(in: location)
            try first.write { try $0.execute(sql: "CREATE TABLE msg(val TEXT)") }
            try first.close()
            let firstKey = try #require(try KeychainSecret.load(account: location.keyAccount))
            try EncryptedDatabase.deleteKey(in: location)

            let second = try EncryptedDatabase.open(in: location)

            #expect(try second.read { try $0.tableExists("msg") } == false)
            let secondKey = try #require(try KeychainSecret.load(account: location.keyAccount))
            #expect(secondKey != firstKey)
        }
    }

    @Test("spec:sign-in-session/unreadable-database-key-deletes-nothing")
    func unreadableKey_throws_andKeepsTheFile() throws {
        try withTemporaryLocation { location in
            let queue = try EncryptedDatabase.open(in: location)
            try queue.write { try $0.execute(sql: "CREATE TABLE msg(val TEXT)") }
            try queue.close()
            let file = location.directory.appendingPathComponent("cloak.sqlite")
            let bytes = try Data(contentsOf: file)
            let unreadable = Data([0xFF, 0xFE])
            let item: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccount as String: location.keyAccount]
            try #require(SecItemUpdate(
                item as CFDictionary, [kSecValueData as String: unreadable] as CFDictionary) == errSecSuccess)

            let error = #expect(throws: KeychainSecret.KeychainError.self) {
                try EncryptedDatabase.open(in: location)
            }

            guard case .undecodable = error else {
                Issue.record("expected undecodable, got \(String(describing: error))")
                return
            }
            #expect(Log.kind(of: try #require(error)) == "keychain case=undecodable")
            #expect(try Data(contentsOf: file) == bytes)
            var stored: CFTypeRef?
            let query = item.merging([kSecReturnData as String: true]) { $1 }
            try #require(SecItemCopyMatching(query as CFDictionary, &stored) == errSecSuccess)
            #expect(stored as? Data == unreadable)
        }
    }

    @Test func deleteFiles_removesTheDatabaseAndItsSideFiles() throws {
        try withTemporaryLocation { location in
            let names = ["cloak.sqlite", "cloak.sqlite-journal", "cloak.sqlite-wal", "cloak.sqlite-shm", "other"]
            for name in names {
                try Data("x".utf8).write(to: location.directory.appendingPathComponent(name))
            }

            try EncryptedDatabase.deleteFiles(in: location)

            #expect(try FileManager.default.contentsOfDirectory(atPath: location.directory.path) == ["other"])
            #expect(throws: Never.self) { try EncryptedDatabase.deleteFiles(in: location) }
        }
    }

    @Test func deleteKey_withNoKey_succeeds() throws {
        try withTemporaryLocation { location in
            #expect(throws: Never.self) { try EncryptedDatabase.deleteKey(in: location) }
        }
    }

    @Test func leftoverThatCannotBeDeleted_throws_andStoresNoKey() throws {
        try withTemporaryLocation { location in
            let file = location.directory.appendingPathComponent("cloak.sqlite")
            try Data("leftover".utf8).write(to: file)
            let path = location.directory.path
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }

            #expect(throws: CocoaError.self) { try EncryptedDatabase.open(in: location) }

            #expect(try KeychainSecret.load(account: location.keyAccount) == nil)
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }

    // MARK: - Reading a database that may be closed

    @Test func readUnlessClosed_whileOpen_returnsTheValue() throws {
        try withTemporaryLocation { location in
            let queue = try EncryptedDatabase.open(in: location)
            try queue.write { try $0.execute(sql: "CREATE TABLE msg(val TEXT); INSERT INTO msg VALUES ('hi')") }

            #expect(try queue.readUnlessClosed { try String.fetchOne($0, sql: "SELECT val FROM msg") } == "hi")
            #expect(try queue.readUnlessClosed { try $0.tableExists("msg") })
        }
    }

    /// GRDB's own `read` crashes here.
    @Test func readUnlessClosed_onceClosed_throws() throws {
        try withTemporaryLocation { location in
            let queue = try EncryptedDatabase.open(in: location)
            try queue.write { try $0.execute(sql: "CREATE TABLE msg(val TEXT)") }
            try queue.close()

            #expect(throws: DatabaseError.self) {
                try queue.readUnlessClosed { try String.fetchOne($0, sql: "SELECT val FROM msg") }
            }
            #expect(throws: DatabaseError.self) { try queue.readUnlessClosed { try $0.tableExists("msg") } }
        }
    }

    /// Work that outlives a sign-out can still hold the closed queue when iOS sends these. By default GRDB cleans up
    /// memory for both, which crashes on a closed queue.
    @MainActor @Test func closedQueue_survivesAMemoryWarningAndTheBackground() throws {
        try withTemporaryLocation { location in
            let queue = try EncryptedDatabase.open(in: location)
            try queue.close()

            NotificationCenter.default.post(
                name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
            NotificationCenter.default.post(
                name: UIApplication.didEnterBackgroundNotification, object: UIApplication.shared)

            // The clean-up would run on the queue, so this waits for it.
            #expect(throws: DatabaseError.self) { try queue.readUnlessClosed { try $0.tableExists("msg") } }
        }
    }

    /// Runs `body` with a folder and a Keychain account of its own, and removes both afterwards.
    private func withTemporaryLocation(_ body: (DatabaseLocation) throws -> Void) throws {
        let location = DatabaseLocation(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("cloak-db-\(UUID().uuidString)", isDirectory: true),
            keyAccount: "cloak.test.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        defer {
            try? KeychainSecret.delete(account: location.keyAccount)
            try? FileManager.default.removeItem(at: location.directory)
        }
        try body(location)
    }
}
