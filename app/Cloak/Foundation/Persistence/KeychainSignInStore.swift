import Foundation
import Security

/// The saved sign-in. "No item" and "cannot be read" are different answers: a caller may act on the first,
/// but must delete nothing after the second.
protocol SignInStore: Sendable {
    /// `nil` only when nothing is saved.
    func load() throws -> AuthTokens?
    /// Replaces any saved sign-in.
    func save(_ tokens: AuthTokens) throws
    /// Succeeds when nothing is saved.
    func delete() throws
}

/// The sign-in as one generic-password Keychain item holding JSON, readable after the first unlock and never
/// copied to another device (keel-ios:auth-and-security §16.1).
struct KeychainSignInStore: SignInStore {
    private let account: String

    init(account: String = "cloak.sign-in") {
        self.account = account
    }

    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
    }

    func load() throws -> AuthTokens? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw KeychainSecret.KeychainError.status(status)
        }
        return try JSONDecoder().decode(AuthTokens.self, from: data)
    }

    func save(_ tokens: AuthTokens) throws {
        let value: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(tokens),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item.merging(value) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainSecret.KeychainError.status(status) }
    }

    func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainSecret.KeychainError.status(status)
        }
    }
}
