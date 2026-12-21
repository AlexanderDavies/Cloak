import Foundation

/// Why a URL load failed before any reply arrived, when the cause is worth telling the user apart.
enum URLErrorCause: Equatable, Sendable {
    /// The device has no usable network.
    case offline
    /// The device is online but the server cannot be reached or is too slow.
    case unreachable

    init?(_ code: URLError.Code) {
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            self = .offline
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut:
            self = .unreachable
        default:
            return nil
        }
    }
}
