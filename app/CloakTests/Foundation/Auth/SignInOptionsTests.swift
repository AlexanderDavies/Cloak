import Testing
@testable import Cloak

@Suite struct SignInOptionsTests {
    @Test("spec:onboarding/every-sign-in-asks-for-credentials")
    func signIn_usesPrivateBrowserSession_andAsksForOfflineAccess() {
        #expect(SignInOptions.prefersEphemeralSession)
        #expect(SignInOptions.scopes == ["openid", "profile", "offline_access"])
    }
}
