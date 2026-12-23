import Foundation
import GRDB
import Testing
@testable import Cloak

@Suite struct GRDBDeviceOwnerStoreTests {
    private func openDatabase(at path: String = ":memory:") throws -> DatabaseQueue {
        try EncryptedDatabase.open(path: path, passphrase: "test-pass")
    }

    @Test func owner_isNilAtFirst() throws {
        let store = try GRDBDeviceOwnerStore(database: openDatabase())

        #expect(try store.owner() == nil)
    }

    @Test func setOwner_survivesReopening() throws {
        let path = NSTemporaryDirectory() + "owner-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let first = try openDatabase(at: path)
        try GRDBDeviceOwnerStore(database: first).setOwner("alice")
        try first.close()

        let reopened = try GRDBDeviceOwnerStore(database: openDatabase(at: path))

        #expect(try reopened.owner() == "alice")
    }

    @Test func setOwner_again_withTheSameSub_succeeds() throws {
        let store = try GRDBDeviceOwnerStore(database: openDatabase())
        try store.setOwner("alice")

        try store.setOwner("alice")

        #expect(try store.owner() == "alice")
    }

    @Test func setOwner_withAnotherSub_throws_andKeepsTheFirst() throws {
        let store = try GRDBDeviceOwnerStore(database: openDatabase())
        try store.setOwner("alice")

        #expect(throws: DeviceOwnerError.anotherOwner) { try store.setOwner("bob") }
        #expect(try store.owner() == "alice")
    }

    @Test func owner_withUnreadableTable_throws() throws {
        let database = try openDatabase()
        let store = try GRDBDeviceOwnerStore(database: database)
        try database.write { try $0.execute(sql: "DROP TABLE device_owner") }

        #expect(throws: DatabaseError.self) { try store.owner() }
    }
}
