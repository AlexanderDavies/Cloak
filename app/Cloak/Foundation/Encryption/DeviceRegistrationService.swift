import Foundation

/// Tracks whether this device has published its bundle (persisted in the encrypted DB).
protocol RegistrationState: Sendable {
    /// Throws when the flag cannot be read: an unknown state must not be taken for "unregistered".
    func isRegistered() throws -> Bool
    func markRegistered()
}

/// Orchestrates first-run device key registration (app/CLAUDE.md encryption boundary).
///
/// On the first launch `ensureRegistered(tokens:)` generates key material, builds the public
/// bundle, publishes it to the server, then marks the device registered. On failure the device
/// stays unregistered and a retry publishes the stored identity again with new one-time prekeys.
/// Once registered, the method is a no-op; if the flag or the stored keys cannot be read it
/// throws instead, so the setup screen offers a retry.
struct DeviceRegistrationService: Sendable {
    let publisher: DeviceKeyPublisher
    let vault: DeviceKeyVault
    let state: RegistrationState
    let oneTimeCount: Int

    /// Generates key material (or reuses the stored identity), persists the private keys, then
    /// publishes the bundle. No-op if already registered. Throws, generating nothing, if the flag or
    /// the stored keys cannot be read. Throws on persist or publish failure, leaving the device
    /// unregistered so the next launch retries.
    func ensureRegistered(tokens: any AccessTokens) async throws {
        // An unreadable flag throws here, before any key is generated: guessing "unregistered" would
        // replace the identity of a device that may already be registered.
        if try state.isRegistered() { return }
        // A stored identity may already be on the server (a publish can succeed and the flag write
        // still fail), so it is reused, never replaced. One-time prekeys are always new, with ids
        // past every earlier one: the server may already have handed out the earlier ones.
        let stored = try vault.storedKeys()
        let firstId = try vault.nextOneTimePreKeyId()
        let keys = if let stored {
            stored.replacingOneTimePreKeys(
                SignalKeyGenerator.oneTimePreKeys(count: oneTimeCount, firstId: firstId))
        } else {
            try SignalKeyGenerator.generate(oneTimeCount: oneTimeCount, firstOneTimeId: firstId)
        }
        // Persist the private keys BEFORE publishing so the matching privates back the public
        // bundle the server holds (the server replaces the device's earlier bundle).
        try vault.persist(keys)
        let bundle = try PublicKeyBundle(from: keys, deviceId: 1)
        try await tokens.authorized { try await publisher.publish(bundle, accessToken: $0) }
        state.markRegistered()
    }
}
