import Foundation
import GRDB
import LibSignalClient
import Testing
@testable import Cloak

@Suite struct SetupCompletionTests {
    private func openDatabase() throws -> DatabaseQueue {
        let path = NSTemporaryDirectory() + "setup-completion-\(UUID().uuidString).sqlite"
        return try EncryptedDatabase.open(path: path, passphrase: "k")
    }

    /// A database with the key tables but no `local_identity` row.
    private func databaseWithKeyTables() throws -> DatabaseQueue {
        let database = try openDatabase()
        _ = try SignalKeyStore(database: database, identity: IdentityKeyPair.generate(), registrationId: 7)
        return database
    }

    private func isKeysUnavailable(_ completion: SetupCompletion) -> Bool {
        if case .keysUnavailable = completion { return true }
        return false
    }

    @Test("spec:onboarding/unloadable-keys-after-setup-show-the-key-error")
    func missingOrUnreadableKeys_areKeysUnavailable_withTheKeyErrorText() throws {
        let noTables = try openDatabase()
        #expect(isKeysUnavailable(SetupCompletion.resolve(database: noTables)))

        let noRow = try databaseWithKeyTables()
        #expect(isKeysUnavailable(SetupCompletion.resolve(database: noRow)))

        let unreadable = try databaseWithKeyTables()
        try unreadable.write { connection in
            try connection.execute(
                sql: "INSERT INTO local_identity(id, keypair, registration_id) VALUES (0, ?, 7)",
                arguments: [Data([1, 2, 3])])
        }
        #expect(isKeysUnavailable(SetupCompletion.resolve(database: unreadable)))

        #expect(String(localized: SetupCompletion.keyErrorTitle) == "Encryption keys unavailable")
        #expect(
            String(localized: SetupCompletion.keyErrorMessage)
                == "Cloak couldn't load this device's encryption keys. Please restart the app.")
    }

    @Test func storedIdentity_isReady() throws {
        let database = try openDatabase()
        let keys = try SignalKeyGenerator.generate(oneTimeCount: 1)
        try GRDBDeviceKeyVault(database: database).persist(keys)

        guard case let .ready(store) = SetupCompletion.resolve(database: database) else {
            Issue.record("expected .ready")
            return
        }
        let identity = try store.identityKeyPair(context: NullContext())
        #expect(identity.serialize() == keys.identityKeyPair.serialize())
        #expect(try store.localRegistrationId(context: NullContext()) == keys.registrationId)
    }
}
