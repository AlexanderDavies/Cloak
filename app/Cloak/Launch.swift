import Foundation

/// Why the app could not start (App layer, beside `AppConfig`). Each case has fixed, localizable text; the underlying
/// error is only logged by kind (keel-ios:api-and-errors §14.2).
enum LaunchFailure: Equatable, Sendable {
    /// A build configuration value (`Config/<configuration>.xcconfig`) is missing or invalid.
    case configuration
    /// The local encrypted database could not be opened.
    case storage

    var title: LocalizedStringResource {
        switch self {
        case .configuration: "Cloak isn't set up"
        case .storage: "Local storage unavailable"
        }
    }

    var message: LocalizedStringResource {
        switch self {
        case .configuration:
            "This build is missing its server settings, so Cloak can't connect. Install an updated version of the app."
        case .storage:
            "Cloak couldn't open its local encrypted database. Please restart the app."
        }
    }
}

/// The outcome of launch: the configuration and the opened graph, or why the app cannot start.
enum Launch<Graph> {
    case ready(AppConfig, Graph)
    case failed(LaunchFailure)

    /// A missing configuration fails before the store is touched; otherwise `openGraph` opens the store for the
    /// API base URL and returns `nil` when it cannot.
    static func resolve(config: AppConfig?, openGraph: (URL) -> Graph?) -> Launch {
        guard let config else { return .failed(.configuration) }
        guard let graph = openGraph(config.apiBaseURL) else { return .failed(.storage) }
        return .ready(config, graph)
    }

    var failure: LaunchFailure? {
        if case let .failed(failure) = self { return failure }
        return nil
    }
}
