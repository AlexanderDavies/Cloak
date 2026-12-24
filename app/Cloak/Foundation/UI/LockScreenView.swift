import SwiftUI

/// Hides the app while it is locked or not active: the logo, with the title and the Unlock button while locked. Pure
/// view: all behaviour lives in ``AppLock`` (verified by units); excluded from coverage.
struct LockScreenView: View {
    let lock: AppLock

    var body: some View {
        // Centred when it fits; scrolls at accessibility sizes instead of clipping.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content.frame(maxWidth: .infinity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground), ignoresSafeAreaEdges: .all)
    }

    private var content: some View {
        VStack(spacing: 16) {
            Image("CloakLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .accessibilityHidden(true)
            if lock.isLocked {
                Text("Cloak is locked")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("lockScreen")
                Button("Unlock") { Task { await lock.unlock() } }
                    .font(.headline)
                    // White on system purple is below WCAG AA's 4.5:1.
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(.primary)
                    .accessibilityIdentifier("unlock")
            }
        }
        .padding()
    }
}

/// Never confirms the owner, so the lock screen stays up. Previews only.
private struct PreviewAuthenticator: DeviceAuthenticator {
    let hasPasscode = true
    func confirmOwner(reason: LocalizedStringResource) async -> Bool { false }
}

@MainActor
private func previewLock(locked: Bool) -> AppLock {
    let lock = AppLock(authenticator: PreviewAuthenticator())
    lock.isSignedIn = locked
    lock.lockAtLaunch()
    return lock
}

#Preview("Locked") {
    LockScreenView(lock: previewLock(locked: true))
}

#Preview("Locked, dark") {
    LockScreenView(lock: previewLock(locked: true))
        .preferredColorScheme(.dark)
}

#Preview("Locked, large type") {
    LockScreenView(lock: previewLock(locked: true))
        .dynamicTypeSize(.accessibility5)
}

#Preview("Covered, not locked: logo only") {
    LockScreenView(lock: previewLock(locked: false))
}
