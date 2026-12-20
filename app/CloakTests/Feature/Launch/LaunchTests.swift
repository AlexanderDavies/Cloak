import Foundation
import Testing
@testable import Cloak

struct LaunchTests {
    private let config = AppConfig(
        apiBaseURL: URL(string: "https://api.example.com")!,
        oidcIssuer: URL(string: "https://id.example.com/realms/cloak")!,
        oidcClientID: "cloak-ios")

    @Test("spec:onboarding/missing-configuration-shows-the-configuration-error")
    func missingConfiguration_failsWithConfiguration_withoutOpeningTheStore() {
        var opened = false
        let launch = Launch<Int>.resolve(config: nil) { _ in
            opened = true
            return 1
        }
        #expect(launch.failure == .configuration)
        #expect(!opened)
        #expect(LaunchFailure.configuration.title == "Cloak isn't set up")
        #expect(LaunchFailure.configuration.message == """
            This build is missing its server settings, so Cloak can't connect. \
            Install an updated version of the app.
            """)
    }

    @Test("spec:onboarding/unopenable-database-shows-the-storage-error")
    func unopenableStore_failsWithStorage() {
        let launch = Launch<Int>.resolve(config: config) { _ in nil }
        #expect(launch.failure == .storage)
        #expect(LaunchFailure.storage.title == "Local storage unavailable")
        #expect(LaunchFailure.storage.message
            == "Cloak couldn't open its local encrypted database. Please restart the app.")
    }

    @Test func validConfigurationAndStore_isReady_withTheGraphOpenedForTheAPIBase() {
        var openedWith: URL?
        let launch = Launch<Int>.resolve(config: config) { url in
            openedWith = url
            return 42
        }
        #expect(launch.failure == nil)
        guard case let .ready(readyConfig, graph) = launch else {
            Issue.record("expected ready, got \(launch)")
            return
        }
        #expect(readyConfig == config)
        #expect(graph == 42)
        #expect(openedWith == config.apiBaseURL)
    }
}
