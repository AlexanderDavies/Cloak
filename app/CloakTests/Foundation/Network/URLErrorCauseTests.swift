import Testing
import Foundation
@testable import Cloak

@Suite struct URLErrorCauseTests {
    @Test(arguments: [
        URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff
    ])
    func offlineCodes_areOffline(code: URLError.Code) {
        #expect(URLErrorCause(code) == .offline)
    }

    @Test(arguments: [
        URLError.Code.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut
    ])
    func unreachableCodes_areUnreachable(code: URLError.Code) {
        #expect(URLErrorCause(code) == .unreachable)
    }

    @Test(arguments: [URLError.Code.badURL, .cancelled, .secureConnectionFailed])
    func otherCodes_areNil(code: URLError.Code) {
        #expect(URLErrorCause(code) == nil)
    }
}
