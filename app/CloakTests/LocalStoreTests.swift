import Foundation
import Security
import Testing
@testable import Cloak

/// Opening the store at launch, and what that does with the web cache and cookies.
struct LocalStoreTests {
    /// The sign-out stopped after deleting the key, so the web cache and cookies are still the old account's.
    @Test("spec:sign-in-session/interrupted-sign-out-finishes-at-the-next-launch")
    func keyMissing_filesLeft_emptiesTheWebCacheAndCookies() throws {
        try withTemporaryLocation { location in
            let web = try WebTraces.separate()
            try LocalStore.open(in: location, web: web).database.close()
            try EncryptedDatabase.deleteKey(in: location)
            try web.leaveSome()

            _ = try LocalStore.open(in: location, web: web)

            #expect(try web.left().isEmpty)
        }
    }

    /// The user sees the storage error, but these two need not stay until a launch that can delete the files.
    @Test func keyMissing_filesCannotBeDeleted_stillEmptiesTheWebCacheAndCookies() throws {
        try withTemporaryLocation { location in
            let web = try WebTraces.separate()
            try LocalStore.open(in: location, web: web).database.close()
            try EncryptedDatabase.deleteKey(in: location)
            try web.leaveSome()
            let path = location.directory.path
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }

            #expect(throws: CocoaError.self) { try LocalStore.open(in: location, web: web) }

            #expect(try web.left().isEmpty)
        }
    }

    @Test func keyPresent_keepsTheWebCacheAndCookies() throws {
        try withTemporaryLocation { location in
            let web = try WebTraces.separate()
            try LocalStore.open(in: location, web: web).database.close()
            try web.leaveSome()

            _ = try LocalStore.open(in: location, web: web)

            #expect(try web.left() == ["response", "cookie"])
        }
    }

    /// Only "no such item" means that the key is missing.
    @Test func keyUnreadable_keepsTheWebCacheAndCookies() throws {
        try withTemporaryLocation { location in
            let web = try WebTraces.separate()
            try LocalStore.open(in: location, web: web).database.close()
            let item: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: location.keyAccount]
            try #require(SecItemUpdate(
                item as CFDictionary, [kSecValueData as String: Data([0xFF, 0xFE])] as CFDictionary) == errSecSuccess)
            try web.leaveSome()

            #expect(throws: KeychainSecret.KeychainError.self) { try LocalStore.open(in: location, web: web) }

            #expect(try web.left() == ["response", "cookie"])
        }
    }

    /// The sign-out itself empties them too; opening the next store would hide it if it did not.
    @Test func deleteData_emptiesTheWebCacheAndCookies() throws {
        try withTemporaryLocation { location in
            let web = try WebTraces.separate()
            let store = try LocalStore.open(in: location, web: web)
            try web.leaveSome()

            try LocalDataEraser(database: store.database, location: location, web: web).deleteData()

            #expect(try web.left().isEmpty)
        }
    }
}
