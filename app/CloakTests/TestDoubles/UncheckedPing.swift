@testable import Cloak

/// For the transports of tests that never check their connection.
extension MessageTransport {
    func ping() async throws {}
}
