import Foundation
import Security
import Testing
@testable import Cloak

/// The real Keychain on the simulator, under an account of its own that is deleted afterwards.
@Suite final class KeychainSignInStoreTests {
    private let account = "cloak.test.sign-in.\(UUID().uuidString)"
    private var store: KeychainSignInStore { KeychainSignInStore(account: account) }

    private var itemQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
    }

    deinit {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrAccount as String: account] as CFDictionary)
    }

    private func tokens(_ name: String) -> AuthTokens {
        AuthTokens(accessToken: "access-\(name)", refreshToken: "refresh-\(name)",
                   accessTokenExpiry: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func load_withNoItem_isNil() throws {
        #expect(try store.load() == nil)
    }

    @Test func saveTwice_loadReturnsTheLatest() throws {
        try store.save(tokens("first"))
        try store.save(tokens("second"))

        #expect(try store.load() == tokens("second"))
    }

    @Test func delete_twice_succeeds_andLoadIsNil() throws {
        try store.save(tokens("first"))

        try store.delete()
        try store.delete()

        #expect(try store.load() == nil)
    }

    @Test func undecodableItem_throws_andIsKept() throws {
        let undecodable = Data("not a sign-in".utf8)
        var item = itemQuery
        item[kSecValueData as String] = undecodable
        try #require(SecItemAdd(item as CFDictionary, nil) == errSecSuccess)

        #expect(throws: DecodingError.self) { try store.load() }

        var query = itemQuery
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        #expect(SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess)
        #expect(result as? Data == undecodable)
    }

    @Test func savedItem_isThisDeviceOnly_afterFirstUnlock() throws {
        try store.save(tokens("first"))

        var query = itemQuery
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        try #require(SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess)
        let attributes = try #require(result as? [String: Any])

        #expect(attributes[kSecAttrAccessible as String] as? String
            == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    @Test func keychainError_isLoggedByItsStatusCode() {
        #expect(Log.kind(of: KeychainSecret.KeychainError.status(errSecInteractionNotAllowed))
            == "keychain status=-25308")
        #expect(Log.kind(of: KeychainSecret.KeychainError.random) == "keychain case=random")
    }
}
