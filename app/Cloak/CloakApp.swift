import OSLog
import SwiftUI

@main
struct CloakApp: App {
    private let startup = AppStartup.live()

    var body: some Scene {
        WindowGroup {
            StartupView(startup: startup)
        }
    }
}

/// The running graph's screens, or the launch error. A view of its own, so that it is drawn again when a sign-out
/// replaces the graph.
private struct StartupView: View {
    let startup: AppStartup

    var body: some View {
        switch startup.outcome {
        case let .success(graph):
            // A new identity for each graph, so no view state survives a sign-out.
            RootView(graph: graph).id(startup.generation)
        case let .failure(failure):
            // `EncryptedDatabase.open(in:)` can throw (Keychain/SQLCipher) and the configuration can be
            // missing or invalid; either way show a fixed error screen rather than crashing the app at launch.
            ErrorStateView(title: failure.title, message: failure.message)
        }
    }
}

// Composition root (keel-ios:architecture). Endpoints come from the build configuration (AppConfig).
private extension AppStartup {
    private static let log = Log.logger(category: "app")
    private static let web = WebTraces(cache: .shared, cookies: .shared)

    /// The encrypted store with the place it was opened in, where signing out deletes it.
    private struct OpenStore {
        let store: LocalStore
        let location: DatabaseLocation
    }

    static func live() -> AppStartup {
        AppStartup { onSignedOut in
            switch Launch.resolve(config: loadConfig(), openGraph: { _ in openStore() }) {
            case let .ready(config, websocketURL, opened):
                .success(AppGraph(
                    config: config, websocketURL: websocketURL, store: opened.store,
                    edges: edges(config: config, opened: opened), onSignedOut: onSignedOut))
            case let .failed(failure):
                .failure(failure)
            }
        }
    }

    private static func edges(config: AppConfig, opened: OpenStore) -> AppEdges {
        AppEdges(
            tokenService: KeycloakTokenClient(
                issuer: config.oidcIssuer, clientId: config.oidcClientID,
                runner: URLSessionHTTPFormRunner(), now: { Date() }),
            signIns: KeychainSignInStore(),
            authenticator: LocalDeviceAuthenticator(),
            publisher: HTTPDeviceKeyPublisher(baseURL: config.apiBaseURL, runner: URLSessionHTTPRunner()),
            data: LocalDataEraser(
                database: opened.store.database, location: opened.location, web: web))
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

    /// Opens the encrypted store, or returns `nil` if it cannot be opened.
    private static func openStore() -> OpenStore? {
        do {
            let location = try DatabaseLocation.standard()
            let store = try LocalStore.open(in: location, web: web)
            // Best-effort: if it fails, an interrupted send keeps showing "Sending…" until a later launch.
            do {
                try store.messages.failInterruptedSends()
            } catch {
                log.error("Marking interrupted sends failed \(Log.kind(of: error), privacy: .public)")
            }
            return OpenStore(store: store, location: location)
        } catch {
            log.error("Local store failed to open \(Log.kind(of: error), privacy: .public)")
            return nil
        }
    }
}
