import Foundation

extension URL {
    /// The WebSocket endpoint (`/ws`) for this HTTP(S) API base URL: `wss` for `https`, `ws` for `http`, compared
    /// without case as `AppConfig` accepts it; `nil` for any other scheme. The bearer token rides on the handshake,
    /// so an `https` base must never fall back to an unencrypted socket.
    var websocketEndpoint: URL? {
        let socketScheme: String
        switch scheme?.lowercased() {
        case "https": socketScheme = "wss"
        case "http": socketScheme = "ws"
        default: return nil
        }
        var comps = URLComponents(url: self, resolvingAgainstBaseURL: false)
        comps?.scheme = socketScheme
        comps?.path = "/ws"
        return comps?.url
    }
}
