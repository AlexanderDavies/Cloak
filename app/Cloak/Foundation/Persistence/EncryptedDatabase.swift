import Foundation
import GRDB

/// Opens a SQLCipher-encrypted GRDB database (keel-ios:data-and-sync). Holds all private key material at rest.
enum EncryptedDatabase {
    /// Opens (creating if needed) an encrypted DB at `path` using `passphrase` as the SQLCipher key.
    static func open(path: String, passphrase: String) throws -> DatabaseQueue {
        var config = Configuration()
        // On by default, it cleans up on a memory warning and in the background, and in GRDB 6.24.1 that crashes on a
        // closed queue. A sign-out closes the queue while other work can still hold it.
        config.automaticMemoryManagement = false
        config.prepareDatabase { conn in
            try conn.usePassphrase(passphrase)
        }
        return try DatabaseQueue(path: path, configuration: config)
    }

    /// Opens the database at `location` with its Keychain-held passphrase. Files whose key is gone can never be read
    /// again, so they are deleted before a new key is made; if that fails, no key is stored and the next call retries.
    /// - Parameter whenKeyIsMissing: runs first when there is no key, so that a launch cut short here runs it again.
    static func open(in location: DatabaseLocation, whenKeyIsMissing: () -> Void = {}) throws -> DatabaseQueue {
        if try KeychainSecret.load(account: location.keyAccount) == nil {
            whenKeyIsMissing()
            try deleteFiles(in: location)
        }
        let passphrase = try KeychainSecret.loadOrCreate(account: location.keyAccount)
        return try open(path: location.file.path, passphrase: passphrase)
    }

    /// Deletes the passphrase, which leaves the database unreadable.
    static func deleteKey(in location: DatabaseLocation) throws {
        try KeychainSecret.delete(account: location.keyAccount)
    }

    /// Deletes the database file and the side files SQLite may have left beside it.
    static func deleteFiles(in location: DatabaseLocation) throws {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            do {
                try FileManager.default.removeItem(atPath: location.file.path + suffix)
            } catch CocoaError.fileNoSuchFile {
                // Already gone.
            }
        }
    }
}

/// Where the encrypted database lives: its folder, and the Keychain account that holds its passphrase.
struct DatabaseLocation: Sendable {
    let directory: URL
    let keyAccount: String

    fileprivate var file: URL { directory.appendingPathComponent("cloak.sqlite") }

    /// The app's own database, in Application Support.
    static func standard() throws -> DatabaseLocation {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return DatabaseLocation(directory: directory, keyAccount: "cloak.db.key")
    }
}
