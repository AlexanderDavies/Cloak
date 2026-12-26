import OSLog
import SwiftUI

@main
struct CloakApp: App {
    private let startup = AppStartup()

    var body: some Scene {
        WindowGroup {
            switch startup.outcome {
            case let .success(graph):
                RootView(graph: graph)
            case let .failure(failure):
                // `EncryptedDatabase.open(in:)` can throw (Keychain/SQLCipher) and the configuration can be
                // missing or invalid; either way show a fixed error screen rather than crashing the app at launch.
                ErrorStateView(title: failure.title, message: failure.message)
            }
        }
    }
}

/// Starts the app once, when its first screen is built: SwiftUI evaluates `body` again whenever it likes, and iOS can
/// create the `App` ahead of time, before the Keychain is readable.
@MainActor
private final class AppStartup {
    private static let log = Log.logger(category: "app")

    enum Outcome {
        case success(AppGraph)
        case failure(LaunchFailure)
    }

    // Composition root (keel-ios:architecture). Endpoints come from the build configuration (AppConfig).
    private(set) lazy var outcome: Outcome = {
        switch Launch.resolve(config: Self.loadConfig(), openGraph: { _ in Self.openStore() }) {
        case let .ready(config, websocketURL, store):
            let graph = AppGraph(config: config, websocketURL: websocketURL, store: store)
            graph.start()
            return .success(graph)
        case let .failed(failure):
            return .failure(failure)
        }
    }()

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
    private static func openStore() -> LocalStore? {
        do {
            let store = try LocalStore(database: EncryptedDatabase.open(in: .standard()))
            // Best-effort: if it fails, an interrupted send keeps showing "Sending…" until a later launch.
            do {
                try store.messages.failInterruptedSends()
            } catch {
                log.error("Marking interrupted sends failed \(Log.kind(of: error), privacy: .public)")
            }
            return store
        } catch {
            log.error("Local store failed to open \(Log.kind(of: error), privacy: .public)")
            return nil
        }
    }
}
