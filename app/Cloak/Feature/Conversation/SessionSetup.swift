import Foundation
import OSLog

/// Sets up the encrypted session with one contact, for one connection's messages.
@MainActor
final class SessionSetup {
    private static let log = Log.logger(category: "conversation")

    /// Called when the contact's keys were fetched and accepted in place of the stored one.
    var onReplaced: (() -> Void)?

    private let recipient: ResolvedRecipient
    private let bundleClient: any PreKeyBundleClient
    private let establisher: any SessionEstablishing
    private let tokens: any AccessTokens

    private var isEstablished = false
    /// In-flight establishment, memoized so concurrent sends share one
    /// (rather than each fetching a bundle + re-running X3DH, consuming extra one-time prekeys).
    private var establishing: Task<Bool, any Error>?
    private var hasEnded = false

    init(
        recipient: ResolvedRecipient, bundleClient: any PreKeyBundleClient, establisher: any SessionEstablishing,
        tokens: any AccessTokens
    ) {
        self.recipient = recipient
        self.bundleClient = bundleClient
        self.establisher = establisher
        self.tokens = tokens
    }

    /// Ensures a PQXDH session with the contact exists, establishing one only if needed.
    ///
    /// - Reuses a session already in the encrypted store (e.g. a re-entered thread), so we don't
    ///   re-run X3DH — which would burn another one-time prekey and reset the Double-Ratchet state.
    /// - Memoizes the in-flight establishment so concurrent sends await one shared attempt
    ///   instead of each fetching a bundle and establishing in parallel.
    /// - Returns: whether it had to replace the contact's stored key, so the callers have used their key fetch.
    func ensure() async throws -> Bool {
        if isEstablished { return false }
        if establisher.hasSession(recipientSub: recipient.sub, deviceId: recipient.deviceId) {
            isEstablished = true
            return false
        }
        try checkNotEnded()
        if let establishing { return try await establishing.value }
        let task = Task { try await establish() }
        establishing = task
        do {
            let replacedKey = try await task.value
            isEstablished = true
            return replacedKey
        } catch {
            establishing = nil  // allow a later send to retry establishment
            throw error
        }
    }

    /// The connection has ended: no new session is set up from here on, not even with keys already being fetched.
    func end() {
        hasEnded = true
        establishing?.cancel()
    }

    /// Fetches the contact's new keys and starts a new session with them.
    func replace() async throws {
        try checkNotEnded()
        let bundle = try await fetchBundle()
        try checkNotEnded()
        try acceptKeys(of: bundle)
        isEstablished = true
    }

    /// Whether `key` is the contact's stored key. Also when that cannot be read: then new keys are fetched, which the
    /// callers limit.
    func usesKey(_ key: Data) -> Bool {
        do {
            return try establisher.storedKey(recipientSub: recipient.sub, deviceId: recipient.deviceId) == key
        } catch {
            Self.log.error("Stored key read failed \(Log.kind(of: error), privacy: .public)")
            return true
        }
    }

    private func establish() async throws -> Bool {
        let bundle = try await fetchBundle()
        try checkNotEnded()
        do {
            try establisher.establishOutbound(with: bundle, recipientSub: recipient.sub)
            return false
        } catch is IdentityKeyMismatchError {
            // Not fetched again: that would use up another one-time prekey.
            try acceptKeys(of: bundle)
            return true
        }
    }

    private func acceptKeys(of bundle: RemotePreKeyBundle) throws {
        try establisher.replaceSession(with: bundle, recipientSub: recipient.sub)
        onReplaced?()
    }

    private func fetchBundle() async throws -> RemotePreKeyBundle {
        try await tokens.authorized { [bundleClient, recipient] in
            try await bundleClient.fetchBundle(sub: recipient.sub, accessToken: $0)
        }
    }

    /// Call after every fetch, which can succeed although it was cancelled, with no suspension before the establisher
    /// is called: the chat's next connection may have set up a session, which this one would replace.
    private func checkNotEnded() throws {
        guard !hasEnded else { throw WebSocketTransportError.notConnected }
    }
}
