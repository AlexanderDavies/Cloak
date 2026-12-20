import GRDB
import LibSignalClient
import OSLog
import SwiftUI
import UIKit

/// Skeleton root: sign in via Keycloak (OIDC-PKCE), then run first-run key setup, then open the
/// conversation list. Pure UI wiring — verified by manual E2E (`./dev.sh up` + run) and the injected
/// view models' units, not by units on the view itself (keel-ios:testing).
struct RootView: View {
    private static let log = Log.logger(category: "app")

    private let auth: AuthService
    private let registration: DeviceRegistrationService
    private let database: DatabaseQueue
    private let baseURL: URL
    /// Built once in `init` from the shared `database` connection — a persistence fault is a
    /// property of the database, not of the signed-in session, so it must not be re-derived (and
    /// possibly re-fail) on every body evaluation, and must not be folded into the auth `if let`
    /// chain where a `nil` here would be indistinguishable from "not signed in yet".
    private let repository: GRDBMessageRepository?
    private let backlogCursor: GRDBBacklogCursor?

    @State private var setupModel: SetupKeysViewModel?
    /// Non-nil once the Signal key store has been reloaded from disk after first-run registration.
    @State private var messagingStore: SignalKeyStore?
    /// The JWT access token captured at login; used to derive `mySub` and as the token-provider value.
    @State private var capturedToken: String?
    @State private var error: String?
    @State private var signingIn = false

    init(
        auth: AuthService,
        registration: DeviceRegistrationService,
        database: DatabaseQueue,
        baseURL: URL
    ) {
        self.auth = auth
        self.registration = registration
        self.database = database
        self.baseURL = baseURL
        // Either failing shows `persistenceFailure`; the cause is logged, never shown.
        do {
            let repository = try GRDBMessageRepository(database: database)
            let backlogCursor = try GRDBBacklogCursor(database: database)
            self.repository = repository
            self.backlogCursor = backlogCursor
        } catch {
            Self.log.error("Message store failed to open \(Log.kind(of: error), privacy: .public)")
            self.repository = nil
            self.backlogCursor = nil
        }
    }

    var body: some View {
        Group {
            if let repository, let backlogCursor {
                signedInContent(repository: repository, backlogCursor: backlogCursor)
            } else {
                persistenceFailure
            }
        }
    }

    /// The signed-in / signing-in / not-yet-signed-in states, gated only on the persistence layer
    /// being healthy — auth state is orthogonal to whether the local database opened successfully.
    @ViewBuilder
    private func signedInContent(repository: GRDBMessageRepository, backlogCursor: GRDBBacklogCursor) -> some View {
        if let store = messagingStore,
           let token = capturedToken,
           let mySub = JWT.subject(of: token),
           let localAddress = try? ProtocolAddress(name: mySub, deviceId: 1),
           let wsURL = Self.websocketURL(from: baseURL) {
            // Build the Slice-2/3 messaging graph and hand it to the conversation list.
            // Structs (lookup, bundleClient, establisher, crypto, historyClient) are value types —
            // recreating them on each body evaluation is fine; ConversationListView preserves its
            // @State (path).
            let lookup = HTTPUserLookupClient(baseURL: baseURL, runner: URLSessionHTTPGetRunner())
            let bundleClient = HTTPPreKeyBundleClient(baseURL: baseURL, runner: URLSessionHTTPGetRunner())
            let establisher = SessionEstablisher(store: store, localAddress: localAddress)
            let crypto = MessageCrypto(store: store, localAddress: localAddress)
            let historyClient = HTTPMessageHistoryClient(baseURL: baseURL, runner: URLSessionHTTPGetRunner())
            let tok = token  // name alias so the @Sendable capture is unambiguous
            let tokenProvider: @Sendable () async throws -> String = { tok }
            let backlogSync = BacklogSync(
                client: historyClient, crypto: crypto, repository: repository,
                cursor: backlogCursor, mySub: mySub, tokenProvider: tokenProvider)
            ConversationListView(
                lookup: lookup,
                bundleClient: bundleClient,
                establisher: establisher,
                crypto: crypto,
                repository: repository,
                mySub: mySub,
                wsURL: wsURL,
                backlogSync: backlogSync,
                tokenProvider: tokenProvider)
        } else if let setupModel {
            SetupKeysView(model: setupModel) { onSetupComplete() }
        } else {
            signIn
        }
    }

    /// Shown when the local encrypted database failed to open — distinct from the sign-in screen so
    /// a persistence fault is never mistaken for (or hidden behind) a signed-out state.
    private var persistenceFailure: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.red)
            Text("Local storage unavailable")
                .font(.headline)
            Text("Cloak couldn't open its local encrypted database. Please restart the app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
    }

    // MARK: - Setup completion

    /// Called by `SetupKeysView` once first-run registration is done. Reloads the persisted
    /// `SignalKeyStore` from disk so the messaging graph can be assembled.
    private func onSetupComplete() {
        do {
            messagingStore = try loadSignalKeyStore()
            if messagingStore == nil {
                error = "Encryption keys missing after setup — please restart the app"
            }
        } catch {
            Self.log.error("Key store load failed \(Log.kind(of: error), privacy: .public)")
            self.error = "Couldn't load the encryption keys. Please restart the app."
        }
    }

    /// Rebuilds a `SignalKeyStore` from the identity that `GRDBDeviceKeyVault.persist` wrote to the
    /// `local_identity` table during registration. Returns `nil` if no identity row exists yet.
    private func loadSignalKeyStore() throws -> SignalKeyStore? {
        guard let (identity, regId) = try SignalKeyStore.loadLocalIdentity(database) else { return nil }
        return try SignalKeyStore(database: database, identity: identity, registrationId: regId)
    }

    /// Converts an HTTP(S) base URL to its WebSocket (WS/WSS) counterpart at path `/ws`.
    private static func websocketURL(from baseURL: URL) -> URL? {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        comps?.scheme = (baseURL.scheme == "https") ? "wss" : "ws"
        comps?.path = "/ws"
        return comps?.url
    }

    // MARK: - Sign-in view

    private var signIn: some View {
        VStack(spacing: 16) {
            Image("CloakLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22))
            Text("Cloak").font(.largeTitle.bold())
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            Button(signingIn ? "Signing in…" : "Sign in") { Task { await signInTapped() } }
                .disabled(signingIn)
        }
    }

    @MainActor
    private func signInTapped() async {
        guard let presenter = Self.topViewController() else {
            error = "No window to present sign-in"
            return
        }
        signingIn = true
        defer { signingIn = false }
        do {
            let token = try await auth.login(presenting: presenter)
            capturedToken = token
            error = nil
            setupModel = SetupKeysViewModel(registration: registration, accessToken: token)
        } catch {
            Self.log.error("Sign-in failed \(Log.kind(of: error), privacy: .public)")
            self.error = "Sign-in failed"
        }
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive }
        return (scene as? UIWindowScene)?.keyWindow?.rootViewController
    }
}
