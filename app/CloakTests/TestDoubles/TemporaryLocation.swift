import Foundation
@testable import Cloak

/// Runs `body` with a folder and a Keychain account of its own, and removes both afterwards.
func withTemporaryLocation(_ body: (DatabaseLocation) throws -> Void) throws {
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
