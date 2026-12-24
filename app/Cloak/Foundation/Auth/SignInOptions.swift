/// What every Keycloak sign-in asks for; ``KeycloakAuthService`` passes these to AppAuth.
enum SignInOptions {
    /// `offline_access` makes the sign-in last 30 days from its last renewal, not Keycloak's browser session.
    static let scopes = ["openid", "profile", "offline_access"]
    /// A private browser session, so Keycloak always asks for credentials: a shared one could sign in whoever is
    /// holding the phone.
    static let prefersEphemeralSession = true
}
