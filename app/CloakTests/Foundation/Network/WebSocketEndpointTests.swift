import Foundation
import Testing
@testable import Cloak

@Suite struct WebSocketEndpointTests {
    private func endpoint(_ base: String) throws -> URL? {
        try #require(URL(string: base)).websocketEndpoint
    }

    @Test func httpsBase_websocketEndpoint_isWssOnWs() throws {
        #expect(try endpoint("https://api.example.com")?.absoluteString == "wss://api.example.com/ws")
    }

    @Test func httpBase_websocketEndpoint_isWsKeepingThePort() throws {
        #expect(try endpoint("http://localhost:8080")?.absoluteString == "ws://localhost:8080/ws")
    }

    /// AppConfig accepts the scheme in any case, so an upper-case HTTPS base must still give an encrypted socket:
    /// the bearer token rides on the handshake.
    @Test func upperCaseHttpsBase_websocketEndpoint_isStillWss() throws {
        #expect(try endpoint("HTTPS://api.example.com")?.absoluteString == "wss://api.example.com/ws")
    }

    @Test func nonHttpBase_websocketEndpoint_isNil() throws {
        #expect(try endpoint("ftp://api.example.com") == nil)
    }
}
