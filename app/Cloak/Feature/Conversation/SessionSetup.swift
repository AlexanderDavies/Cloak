/// Sets up the encrypted session with one contact, for one connection's messages.
@MainActor
final class SessionSetup {
    private let recipient: ResolvedRecipient
    private let bundleClient: any PreKeyBundleClient
    private let establisher: any SessionEstablishing
    private let tokens: any AccessTokens

    private var isEstablished = false
    /// In-flight establishment, memoized so concurrent sends share one
    /// (rather than each fetching a bundle + re-running X3DH, consuming extra one-time prekeys).
    private var establishing: Task<Void, any Error>?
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
    func ensure() async throws {
        if isEstablished { return }
        if establisher.hasSession(recipientSub: recipient.sub, deviceId: recipient.deviceId) {
            isEstablished = true
            return
        }
        guard !hasEnded else { throw WebSocketTransportError.notConnected }
        if let establishing { return try await establishing.value }
        let task = Task { try await establish() }
        establishing = task
        do {
            try await task.value
            isEstablished = true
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

    private func establish() async throws {
        let bundle = try await tokens.authorized { [bundleClient, recipient] in
            try await bundleClient.fetchBundle(sub: recipient.sub, accessToken: $0)
        }
        // The fetch can succeed although it was cancelled. Nothing may suspend between this check and the call: the
        // chat's next connection may have set up a session, which this one would replace.
        guard !hasEnded else { throw WebSocketTransportError.notConnected }
        try establisher.establishOutbound(with: bundle, recipientSub: recipient.sub)
    }
}
