import Foundation

/// Asks iOS to confirm that the person holding the iPhone is its owner.
@MainActor
protocol DeviceAuthenticator: Sendable {
    /// `false` only when iOS says the iPhone has no passcode, so nothing could confirm the owner.
    var hasPasscode: Bool { get }
    /// `true` only when iOS confirmed the owner by Face ID, Touch ID or passcode; any failure is `false`.
    func confirmOwner(reason: LocalizedStringResource) async -> Bool
}
