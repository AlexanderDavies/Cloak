import SwiftUI
import UIKit

/// The sign-in screen. Pure view: all behaviour lives in ``SignInViewModel`` (verified by units); excluded from
/// coverage.
struct SignInView: View {
    let model: SignInViewModel
    let onSignedIn: (AuthTokens) async -> Void

    private var isSigningIn: Bool { model.state == .signingIn }

    var body: some View {
        // Centred when it fits; scrolls at accessibility sizes instead of clipping.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content.frame(maxWidth: .infinity) }
        }
        .onChange(of: model.state) { _, state in
            // The message appears without moving focus, so VoiceOver users would not otherwise hear why.
            if case let .failed(message) = state {
                AccessibilityNotification.Announcement(String(localized: message)).post()
            }
        }
    }

    private var content: some View {
        VStack(spacing: 16) {
            Image("CloakLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .accessibilityHidden(true)
            Text("Cloak").font(.largeTitle.bold())
            if case let .failed(message) = model.state {
                // Red marks the failure on the icon only: red footnote text on white is below WCAG AA's 4.5:1.
                Label {
                    Text(message)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                }
                .font(.footnote)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("signInError")
            }
            Button(isSigningIn ? LocalizedStringKey("Signing in…") : LocalizedStringKey("Sign in")) {
                Task { await signIn() }
            }
            .disabled(isSigningIn)
        }
        .padding()
    }

    private func signIn() async {
        if let tokens = await model.signIn(presenting: Self.presenter()) {
            await onSignedIn(tokens)
        }
    }

    /// From the app's own window, never the key window: that can be the cover's, which goes away.
    private static func presenter() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive }
        return (scene as? UIWindowScene)?.frontAppWindow?.rootViewController
    }
}

/// Answers every sign-in with one fixed outcome, or holds it open for the signing-in state. Previews only.
@MainActor
private struct PreviewAuthService: AuthService {
    /// `nil` keeps the sign-in running.
    let outcome: Result<AuthTokens, SignInError>?

    func login(presenting: UIViewController) async throws -> AuthTokens {
        guard let outcome else {
            try await Task.sleep(for: .seconds(3600))
            throw SignInError.cancelled
        }
        return try outcome.get()
    }
}

/// A model that has already run one sign-in with `outcome`.
@MainActor
private func previewModel(_ outcome: Result<AuthTokens, SignInError>?) -> SignInViewModel {
    let model = SignInViewModel(auth: PreviewAuthService(outcome: outcome))
    Task { _ = await model.signIn(presenting: UIViewController()) }
    return model
}

#Preview("Idle") {
    SignInView(model: SignInViewModel(auth: PreviewAuthService(outcome: nil))) { _ in }
}

#Preview("Signing in") {
    SignInView(model: previewModel(nil)) { _ in }
}

#Preview("Offline") {
    SignInView(model: previewModel(.failure(.offline))) { _ in }
}

#Preview("Unavailable, dark") {
    SignInView(model: previewModel(.failure(.unavailable))) { _ in }
        .preferredColorScheme(.dark)
}

#Preview("Failed, large type") {
    SignInView(model: previewModel(.failure(.failed))) { _ in }
        .dynamicTypeSize(.accessibility3)
}
