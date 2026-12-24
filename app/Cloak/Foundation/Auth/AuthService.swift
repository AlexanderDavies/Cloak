@preconcurrency import AppAuth
import Foundation
import UIKit

/// OIDC-PKCE auth boundary (keel-ios:auth-and-security). `@MainActor` because AppAuth presents UI on the main thread.
@MainActor
protocol AuthService {
    /// Runs OIDC-PKCE against Keycloak; returns the new sign-in's tokens. Throws only ``SignInError``.
    func login(presenting: UIViewController) async throws -> AuthTokens
}

/// AppAuth-based OIDC-PKCE login against the Keycloak `cloak-ios` client.
@MainActor
final class KeycloakAuthService: AuthService {
    private let issuer: URL
    private let clientId: String
    private let redirect = URL(string: "com.cloak.app://oauth-callback")
    private var session: OIDExternalUserAgentSession?

    init(issuer: URL, clientId: String) {
        self.issuer = issuer
        self.clientId = clientId
    }

    enum AuthError: Error { case misconfigured, noToken }

    func login(presenting: UIViewController) async throws -> AuthTokens {
        do {
            return try await signIn(presenting: presenting)
        } catch {
            let logger = Log.logger(category: "auth")
            let diagnostic = SignInErrorMapper.diagnostic(for: error)
            let mapped = SignInErrorMapper.signInError(for: error)
            if mapped == .cancelled {
                logger.info("sign-in cancelled \(diagnostic, privacy: .public)")
            } else {
                logger.error("sign-in failed \(diagnostic, privacy: .public)")
            }
            throw mapped
        }
    }

    private func signIn(presenting: UIViewController) async throws -> AuthTokens {
        guard let redirect else { throw AuthError.misconfigured }

        let config: OIDServiceConfiguration = try await withCheckedThrowingContinuation { cont in
            OIDAuthorizationService.discoverConfiguration(forIssuer: issuer) { cfg, err in
                if let cfg {
                    cont.resume(returning: cfg)
                } else {
                    cont.resume(throwing: err ?? AuthError.misconfigured)
                }
            }
        }

        let request = OIDAuthorizationRequest(
            configuration: config, clientId: clientId, clientSecret: nil,
            scopes: SignInOptions.scopes, redirectURL: redirect,
            responseType: OIDResponseTypeCode, additionalParameters: nil)

        return try await withCheckedThrowingContinuation { cont in
            session = OIDAuthState.authState(
                byPresenting: request, presenting: presenting,
                prefersEphemeralSession: SignInOptions.prefersEphemeralSession
            ) { state, err in
                if let reply = state?.lastTokenResponse, let accessToken = reply.accessToken,
                   let refreshToken = reply.refreshToken, let expiry = reply.accessTokenExpirationDate {
                    cont.resume(returning: AuthTokens(
                        accessToken: accessToken, refreshToken: refreshToken, accessTokenExpiry: expiry))
                } else {
                    cont.resume(throwing: err ?? AuthError.noToken)
                }
            }
        }
    }
}
