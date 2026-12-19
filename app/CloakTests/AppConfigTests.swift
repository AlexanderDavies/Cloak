import Foundation
import Testing
@testable import Cloak

@Suite struct AppConfigTests {
    @Test func debugLocalBundle_load_readsTheXcconfigValues() throws {
        let config = try AppConfig.load()

        #expect(config.apiBaseURL == URL(string: "http://localhost:8080"))
        #expect(config.oidcIssuer == URL(string: "http://localhost:8081/realms/cloak"))
        #expect(config.oidcClientID == "cloak-ios")
    }

    @Test func debugLocalBundle_infoPlist_allowsPlainHTTPToLocalhostOnly() throws {
        let ats = try #require(Bundle.main.infoDictionary?["NSAppTransportSecurity"] as? [String: Any])
        let domains = try #require(ats["NSExceptionDomains"] as? [String: Any])

        #expect(Array(domains.keys) == ["localhost"])
        #expect(ats["NSAllowsArbitraryLoads"] == nil)
    }

    @Test func allKeys_init_parsesEveryValue() throws {
        let config = try AppConfig(info: [
            "API_BASE_URL": "https://api.example.test",
            "OIDC_ISSUER": "https://id.example.test/realms/cloak",
            "OIDC_CLIENT_ID": " cloak-ios "
        ])

        #expect(config == AppConfig(
            apiBaseURL: URL(string: "https://api.example.test")!,
            oidcIssuer: URL(string: "https://id.example.test/realms/cloak")!,
            oidcClientID: "cloak-ios"))
    }

    @Test func emptyBaseURL_init_throwsMissing() {
        // Staging and Release ship with empty values until those environments exist.
        #expect(throws: AppConfig.LoadError.missing(key: "API_BASE_URL")) {
            try AppConfig(info: ["API_BASE_URL": "  ", "OIDC_ISSUER": "", "OIDC_CLIENT_ID": "cloak-ios"])
        }
    }

    @Test func missingIssuer_init_throwsMissing() {
        #expect(throws: AppConfig.LoadError.missing(key: "OIDC_ISSUER")) {
            try AppConfig(info: ["API_BASE_URL": "http://localhost:8080", "OIDC_CLIENT_ID": "cloak-ios"])
        }
    }

    @Test func missingClientID_init_throwsMissing() {
        #expect(throws: AppConfig.LoadError.missing(key: "OIDC_CLIENT_ID")) {
            try AppConfig(info: [
                "API_BASE_URL": "http://localhost:8080", "OIDC_ISSUER": "http://localhost:8081/realms/cloak"
            ])
        }
    }

    @Test func unexpandedBaseURL_init_throwsInvalid() {
        // An xcconfig URL written with a plain double slash is cut at the slashes: "http:".
        #expect(throws: AppConfig.LoadError.invalidURL(key: "API_BASE_URL", value: "http:")) {
            try AppConfig(info: ["API_BASE_URL": "http:"])
        }
    }

    @Test func nonHTTPIssuer_init_throwsInvalid() {
        #expect(throws: AppConfig.LoadError.invalidURL(key: "OIDC_ISSUER", value: "ftp://idp")) {
            try AppConfig(info: ["API_BASE_URL": "http://localhost:8080", "OIDC_ISSUER": "ftp://idp"])
        }
    }
}
