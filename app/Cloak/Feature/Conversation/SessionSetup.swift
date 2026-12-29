import Foundation
import OSLog

/// The server cannot hand out the contact's keys for now (503). Ask again after `wait`, not sooner without a reason.
struct KeysUnavailable: Error {
    let wait: Duration
    /// The server's answer.
    let answer: HTTPStatusError
}

/// Sets up the encrypted session with one contact.
@MainActor
final class SessionSetup {
    private static let log = Log.logger(category: "conversation")

    /// Called when the contact's keys were fetched and accepted in place of the stored one.
    var onReplaced: (() -> Void)?

    private let recipient: ResolvedRecipient
    private let bundleClient: any PreKeyBundleClient
    private let establisher: any SessionEstablishing
    private let tokens: any AccessTokens
    /// Starts again after each fetch that succeeded.
    private var backoff: Backoff

    /// In-flight establishment, memoized so concurrent sends share one
    /// (rather than each fetching a bundle + re-running X3DH, consuming extra one-time prekeys).
    private var establishing: Task<Bool, any Error>?

    init(
        recipient: ResolvedRecipient, bundleClient: any PreKeyBundleClient, establisher: any SessionEstablishing,
        tokens: any AccessTokens, backoff: Backoff
    ) {
        self.recipient = recipient
        self.bundleClient = bundleClient
        self.establisher = establisher
        self.tokens = tokens
        self.backoff = backoff
    }

    /// Ensures a PQXDH session with the contact exists, establishing one only if needed.
    ///
    /// - Reuses a session already in the encrypted store (e.g. a re-entered thread), so we don't
    ///   re-run X3DH — which would burn another one-time prekey and reset the Double-Ratchet state.
    /// - Memoizes the in-flight establishment so concurrent sends await one shared attempt
    ///   instead of each fetching a bundle and establishing in parallel.
    /// - Returns: whether it had to replace the contact's stored key, so the callers have used their key fetch.
    func ensure() async throws -> Bool {
        // Asked every time: a session left unanswered expires, also while the app stays open.
        if try establisher.hasSession(recipientSub: recipient.sub, deviceId: recipient.deviceId) { return false }
        try Task.checkCancellation()
        if let establishing { return try await establishing.value }
        let task = Task { try await establish() }
        establishing = task
        // A later send may need another. It may have begun already, after a ``cancelFetch()``.
        defer { if establishing == task { establishing = nil } }
        return try await task.value
    }

    /// Whoever asked for the session has given up. Keys that come after all are not used, and the next
    /// ``ensure()`` fetches its own. A ``replace()`` is given up by cancelling its task.
    func cancelFetch() {
        establishing?.cancel()
        establishing = nil
    }

    /// Fetches the contact's new keys and starts a new session with them.
    func replace() async throws {
        try Task.checkCancellation()
        let bundle = try await fetchBundle()
        try checkNotGivenUp()
        try acceptKeys(of: bundle)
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
        try checkNotGivenUp()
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

    /// Throws ``KeysUnavailable`` for a 503, which can only be the answer to the fetch: tokens fail with a
    /// `RenewalError`.
    private func fetchBundle() async throws -> RemotePreKeyBundle {
        do {
            let bundle = try await tokens.authorized { [bundleClient, recipient] in
                try await bundleClient.fetchBundle(sub: recipient.sub, accessToken: $0)
            }
            backoff.reset()
            return bundle
        } catch let error as HTTPStatusError where error.status == 503 {
            try checkNotGivenUp()  // or nobody would wait that time
            throw KeysUnavailable(wait: backoff.next(), answer: error)
        }
    }

    /// Call after every fetch, which can succeed although it was cancelled, with no suspension before the establisher
    /// is called: a later connection may have set up a session, which this one would replace.
    private func checkNotGivenUp() throws { try Task.checkCancellation() }
}
