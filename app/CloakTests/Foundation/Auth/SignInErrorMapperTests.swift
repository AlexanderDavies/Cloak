import Testing
import Foundation
@testable import Cloak

@Suite struct SignInErrorMapperTests {
    private static let general = "org.openid.appauth.general"
    private static let authorization = "org.openid.appauth.oauth_authorization"
    private static let token = "org.openid.appauth.oauth_token"
    private static let registration = "org.openid.appauth.oauth_registration"
    private static let http = "org.openid.appauth.remote-http"

    private func error(_ domain: String, _ code: Int, underlying: (any Error)? = nil, text: String? = nil) -> NSError {
        var info: [String: Any] = [:]
        if let underlying { info[NSUnderlyingErrorKey] = underlying }
        if let text { info[NSLocalizedDescriptionKey] = text }
        return NSError(domain: domain, code: code, userInfo: info)
    }

    private func map(_ error: any Error) -> SignInError {
        SignInErrorMapper.signInError(for: error)
    }

    @Test func userOrProgramCancel_isCancelled() {
        #expect(map(error(Self.general, -3)) == .cancelled)
        #expect(map(error(Self.general, -4)) == .cancelled)
    }

    @Test func networkErrorOverOfflineURLError_isOffline() {
        #expect(map(error(Self.general, -5, underlying: URLError(.notConnectedToInternet))) == .offline)
    }

    @Test func networkErrorOverUnreachableURLError_isUnavailable() {
        #expect(map(error(Self.general, -5, underlying: URLError(.timedOut))) == .unavailable)
    }

    @Test func http5xxOr429UnderNetworkOrServerError_isUnavailable() {
        for outer in [-5, -6] {
            for status in [500, 503, 429] {
                let underlying = error(Self.http, status)
                #expect(map(error(Self.general, outer, underlying: underlying)) == .unavailable)
            }
        }
    }

    @Test func oauthServerErrorOrTemporarilyUnavailable_isUnavailable() {
        for domain in [Self.authorization, Self.token] {
            for code in [-7, -8] {
                #expect(map(error(domain, code)) == .unavailable)
            }
        }
    }

    @Test func bareURLError_isClassifiedLikeAWrappedOne() {
        #expect(map(URLError(.notConnectedToInternet)) == .offline)
        #expect(map(URLError(.cannotFindHost)) == .unavailable)
        #expect(map(URLError(.badURL)) == .failed)
    }

    @Test func http4xxUnderNetworkOrServerError_isFailed() {
        for status in [404, 400] {
            #expect(map(error(Self.general, -5, underlying: error(Self.http, status))) == .failed)
            #expect(map(error(Self.general, -6, underlying: error(Self.http, status))) == .failed)
        }
    }

    @Test func otherOAuthErrors_areFailed() {
        #expect(map(error(Self.authorization, -4)) == .failed)
        #expect(map(error(Self.registration, -7)) == .failed)
    }

    @Test func authErrorsAndUnknownErrors_areFailed() {
        #expect(map(KeycloakAuthService.AuthError.misconfigured) == .failed)
        #expect(map(KeycloakAuthService.AuthError.noToken) == .failed)
        #expect(map(NSError(domain: "x", code: 1)) == .failed)
    }

    @Test func diagnostic_namesDomainsAndCodes_only() {
        let underlying = error(Self.http, 503)
        let outer = error(Self.general, -5, underlying: underlying, text: "secret body")
        let text = SignInErrorMapper.diagnostic(for: outer)
        #expect(text == "domain=org.openid.appauth.general code=-5 underlying=org.openid.appauth.remote-http/503")
        #expect(!text.contains("secret"))
        #expect(SignInErrorMapper.diagnostic(for: error(Self.general, -3))
            == "domain=org.openid.appauth.general code=-3 underlying=-")
    }
}
