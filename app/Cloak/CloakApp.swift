import GRDB
import OSLog
import SwiftUI

@main
struct CloakApp: App {
    private static let log = Log.logger(category: "app")

    // Composition root (keel-ios:architecture). Endpoints come from the build configuration (AppConfig).
    private let config: AppConfig? = Self.loadConfig()

    var body: some Scene {
        WindowGroup {
            rootView
        }
    }

    @ViewBuilder
    private var rootView: some View {
        switch Launch.resolve(config: config, openGraph: Self.makeGraph) {
        case let .ready(config, websocketURL, (registration, database)):
            RootView(
                auth: KeycloakAuthService(issuer: config.oidcIssuer, clientId: config.oidcClientID),
                makeSession: { Self.makeSession(config: config) },
                registration: registration,
                database: database,
                baseURL: config.apiBaseURL,
                websocketURL: websocketURL)
        case let .failed(failure):
            // `EncryptedDatabase.openDefault()` can throw (Keychain/SQLCipher) and the configuration can be
            // missing or invalid; either way show a fixed error screen rather than crashing the app at launch.
            ErrorStateView(title: failure.title, message: failure.message)
        }
    }

    /// A session that renews with Keycloak and, until the app can lock, is never saved.
    @MainActor
    private static func makeSession(config: AppConfig) -> SignInSession {
        SignInSession(
            service: KeycloakTokenClient(
                issuer: config.oidcIssuer, clientId: config.oidcClientID,
                runner: URLSessionHTTPFormRunner(), now: { Date() }),
            store: KeychainSignInStore(),
            background: UIKitBackgroundTime(application: .shared),
            canSave: { false },
            now: { Date() })
    }

    /// The build configuration, or `nil` (logged by key) when a value is missing or invalid.
    private static func loadConfig() -> AppConfig? {
        do throws(AppConfig.LoadError) {
            return try AppConfig.load()
        } catch {
            switch error {
            case let .missing(key):
                log.error("Configuration value missing key=\(key, privacy: .public)")
            case let .invalidURL(key, _):
                log.error("Configuration value invalid key=\(key, privacy: .public)")
            }
            return nil
        }
    }

    /// Opens the encrypted store, builds the device-registration service, and returns both so the
    /// composition root can rebuild `SignalKeyStore` from the persisted identity after registration.
    /// Returns `nil` if the store cannot be opened so the caller can fall back to the error state.
    private static func makeGraph(baseURL: URL) -> (DeviceRegistrationService, DatabaseQueue)? {
        do {
            let database = try EncryptedDatabase.openDefault()
            // Best-effort: if it fails, an interrupted send keeps showing "Sending…" until a later launch.
            do {
                try GRDBMessageRepository(database: database).failInterruptedSends()
            } catch {
                log.error("Marking interrupted sends failed \(Log.kind(of: error), privacy: .public)")
            }
            let registration = DeviceRegistrationService(
                publisher: HTTPDeviceKeyPublisher(baseURL: baseURL, runner: URLSessionHTTPRunner()),
                vault: GRDBDeviceKeyVault(database: database),
                state: try GRDBRegistrationState(database: database),
                oneTimeCount: 100)
            return (registration, database)
        } catch {
            log.error("Local store failed to open \(Log.kind(of: error), privacy: .public)")
            return nil
        }
    }
}
