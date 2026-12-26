import Foundation
import Testing
import UIKit
@testable import Cloak

@Suite @MainActor struct SignInViewModelTests {
    private static let tokens = AuthTokens(
        accessToken: "access", refreshToken: "refresh", accessTokenExpiry: Date(timeIntervalSince1970: 1_800_000_000))
    private let generic = "Couldn't sign in. Try again."

    /// The failure text shown, or `nil` when the state is not `failed`.
    private func message(_ model: SignInViewModel) -> String? {
        if case let .failed(message) = model.state { return String(localized: message) }
        return nil
    }

    @Test("spec:onboarding/successful-sign-in-goes-on-to-key-setup")
    func successfulSignIn_returnsTokensOnce_andShowsNoError() async {
        let auth = FakeAuthService([.success(Self.tokens)])
        let model = SignInViewModel(auth: auth)

        let tokens = await model.signIn(presenting: UIViewController())

        #expect(tokens == Self.tokens)
        #expect(auth.calls == 1)
        #expect(model.state == .idle)
    }

    @Test("spec:onboarding/a-second-tap-while-signing-in-is-ignored", .timeLimit(.minutes(1)))
    func secondTapWhileSigningIn_startsNoSecondSignIn() async {
        let auth = FakeAuthService([.success(Self.tokens)], gated: true)
        let model = SignInViewModel(auth: auth)
        let presenter = UIViewController()

        let first = Task { await model.signIn(presenting: presenter) }
        await auth.waitUntilHeld()
        #expect(model.state == .signingIn)

        let second = await model.signIn(presenting: presenter)
        #expect(second == nil)

        auth.release()
        #expect(await first.value == Self.tokens)
        #expect(auth.calls == 1)
        #expect(model.state == .idle)
    }

    @Test("spec:onboarding/cancelled-sign-in-shows-no-error")
    func cancelAfterFailure_clearsTheMessage_andAllowsAnotherTap() async {
        let auth = FakeAuthService([
            .failure(SignInError.offline), .failure(SignInError.cancelled), .success(Self.tokens)
        ])
        let model = SignInViewModel(auth: auth)
        let presenter = UIViewController()

        #expect(await model.signIn(presenting: presenter) == nil)
        #expect(message(model) != nil)

        #expect(await model.signIn(presenting: presenter) == nil)
        #expect(model.state == .idle)

        #expect(await model.signIn(presenting: presenter) == Self.tokens)
        #expect(auth.calls == 3)
    }

    @Test("spec:onboarding/offline-sign-in-says-offline")
    func offline_saysOffline() async {
        let model = SignInViewModel(auth: FakeAuthService([.failure(SignInError.offline)]))

        #expect(await model.signIn(presenting: UIViewController()) == nil)

        #expect(message(model) == "You're offline. Check your connection and try again.")
    }

    @Test("spec:onboarding/unavailable-sign-in-service-says-try-later")
    func unavailable_saysTryLater() async {
        let model = SignInViewModel(auth: FakeAuthService([.failure(SignInError.unavailable)]))

        #expect(await model.signIn(presenting: UIViewController()) == nil)

        #expect(message(model) == "Cloak's sign-in service isn't available right now. Try again in a moment.")
    }

    @Test("spec:onboarding/other-sign-in-failure-shows-a-generic-failure")
    func otherFailureOrNoWindow_showsGenericFailure() async {
        let auth = FakeAuthService([.failure(SignInError.failed)])
        let model = SignInViewModel(auth: auth)

        #expect(await model.signIn(presenting: UIViewController()) == nil)
        #expect(message(model) == generic)
        #expect(auth.calls == 1)

        let noWindowAuth = FakeAuthService([])
        let noWindowModel = SignInViewModel(auth: noWindowAuth)
        #expect(noWindowModel.state == .idle)

        #expect(await noWindowModel.signIn(presenting: nil) == nil)
        #expect(message(noWindowModel) == generic)
        #expect(noWindowAuth.calls == 0)
    }

    @Test("spec:onboarding/ended-sign-in-is-explained")
    func endedNotice_saysMessagesAreStillHere() {
        let model = SignInViewModel(auth: FakeAuthService([]))

        model.show(.ended)

        #expect(message(model) == "Your sign-in has ended. Sign in again to carry on. "
            + "Your messages are still on this iPhone.")
    }

    @Test("spec:onboarding/refused-account-is-explained")
    func otherAccountNotice_saysWhatToDo() {
        let model = SignInViewModel(auth: FakeAuthService([]))

        model.show(.otherAccount)

        #expect(message(model) == "This iPhone has another account's messages. Sign in with that account. "
            + "To use a different one, sign out of that account first or delete Cloak. "
            + "Both remove the messages and keys on this iPhone.")
    }

    @Test func failedNotice_showsGenericFailure() {
        let model = SignInViewModel(auth: FakeAuthService([]))

        model.show(.failed)

        #expect(message(model) == generic)
    }

    @Test func noticeShown_nextAttempt_clearsIt() async {
        let model = SignInViewModel(auth: FakeAuthService([.failure(SignInError.cancelled)]))
        model.show(.ended)

        #expect(await model.signIn(presenting: UIViewController()) == nil)

        #expect(model.state == .idle)
    }

    @Test func nonSignInError_showsGenericFailure() async {
        let model = SignInViewModel(auth: FakeAuthService([.failure(URLError(.badURL))]))

        #expect(await model.signIn(presenting: UIViewController()) == nil)

        #expect(message(model) == generic)
    }
}
