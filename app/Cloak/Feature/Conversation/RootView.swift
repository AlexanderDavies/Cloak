import GRDB
import LibSignalClient
import OSLog
import SwiftUI

/// Skeleton root: sign in via Keycloak (OIDC-PKCE), then run first-run key setup, then open the
/// conversation list. Pure UI wiring — verified by manual E2E (`./dev.sh up` + run) and the injected
/// view models' units, not by units on the view itself (keel-ios:testing).
struct RootView: View {
    private static let log = Log.logger(category: "app")

    private let registration: DeviceRegistrationService
    private let database: DatabaseQueue
    private let baseURL: URL
    /// Resolved once at launch from `baseURL` (`Launch.resolve`), so it is always present here.
    private let websocketURL: URL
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
    @State private var signInModel: SignInViewModel
    /// Set when setup finished but the key store could not be reloaded (`SetupCompletion.keysUnavailable`).
    @State private var keysUnavailable = false

    init(
        auth: AuthService,
        registration: DeviceRegistrationService,
        database: DatabaseQueue,
        baseURL: URL,
        websocketURL: URL
    ) {
        self.registration = registration
        self.database = database
        self.baseURL = baseURL
        self.websocketURL = websocketURL
        _signInModel = State(initialValue: SignInViewModel(auth: auth))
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

    /// The key error, signed-in, key setup and sign-in states, gated only on the persistence layer
    /// being healthy — auth state is orthogonal to whether the local database opened successfully.
    @ViewBuilder
    private func signedInContent(repository: GRDBMessageRepository, backlogCursor: GRDBBacklogCursor) -> some View {
        if keysUnavailable {
            ErrorStateView(title: SetupCompletion.keyErrorTitle, message: SetupCompletion.keyErrorMessage)
        } else if let store = messagingStore,
           let token = capturedToken,
           let mySub = JWT.subject(of: token),
           let localAddress = try? ProtocolAddress(name: mySub, deviceId: 1) {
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
                wsURL: websocketURL,
                backlogSync: backlogSync,
                tokenProvider: tokenProvider)
        } else if let setupModel {
            SetupKeysView(model: setupModel) { onSetupComplete() }
        } else {
            SignInView(model: signInModel) { token in
                capturedToken = token
                setupModel = SetupKeysViewModel(registration: registration, accessToken: token)
            }
        }
    }

    /// Shown when the local encrypted database failed to open — distinct from the sign-in screen so
    /// a persistence fault is never mistaken for (or hidden behind) a signed-out state.
    /// The same text as the App layer's `LaunchFailure.storage`, so one String Catalog entry serves both.
    private var persistenceFailure: some View {
        ErrorStateView(
            title: "Local storage unavailable",
            message: "Cloak couldn't open its local encrypted database. Please restart the app.")
    }

    // MARK: - Setup completion

    /// Called by `SetupKeysView` once first-run registration is done: reloads the persisted key store so the
    /// messaging graph can be assembled, or shows the key error screen.
    private func onSetupComplete() {
        switch SetupCompletion.resolve(database: database) {
        case let .ready(store): messagingStore = store
        case .keysUnavailable: keysUnavailable = true
        }
    }
}
