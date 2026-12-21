import Foundation
import GRDB

/// What first-run key setup leaves behind: the device's key store, reloaded from the encrypted database, or keys
/// that are missing or cannot be read. The cause is logged here; the screen only shows the fixed key error text.
enum SetupCompletion {
    case ready(SignalKeyStore)
    case keysUnavailable

    static let keyErrorTitle: LocalizedStringResource = "Encryption keys unavailable"
    static let keyErrorMessage: LocalizedStringResource =
        "Cloak couldn't load this device's encryption keys. Please restart the app."

    private static let log = Log.logger(category: "app")

    /// Rebuilds the ``SignalKeyStore`` from the identity that registration persisted in `local_identity`.
    static func resolve(database: DatabaseQueue) -> SetupCompletion {
        do {
            guard let (identity, registrationId) = try SignalKeyStore.loadLocalIdentity(database) else {
                log.error("Key store load failed missing")
                return .keysUnavailable
            }
            return .ready(try SignalKeyStore(database: database, identity: identity, registrationId: registrationId))
        } catch {
            log.error("Key store load failed \(Log.kind(of: error), privacy: .public)")
            return .keysUnavailable
        }
    }
}
