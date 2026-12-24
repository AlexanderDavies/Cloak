import LibSignalClient

/// The identity key stored for a contact is not the one that their session or prekey bundle has, so libsignal refuses
/// to encrypt for them or to start a session.
struct IdentityKeyMismatchError: Error {
    /// Runs a libsignal operation and throws this in place of its own error, which stays inside this folder. Every
    /// other error keeps its type.
    static func mapping<T>(_ operation: () throws -> T) throws -> T {
        do {
            return try operation()
        } catch SignalError.untrustedIdentity {
            throw IdentityKeyMismatchError()
        }
    }
}
