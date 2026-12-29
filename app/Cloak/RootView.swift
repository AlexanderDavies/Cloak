import SwiftUI
import UIKit

/// The app's one root: shows the ``SessionModel``'s stage, with the sign-in screen over it when needed. Pure view: the
/// decisions are in the model, the cover in ``SceneCover`` (both verified by units); excluded from coverage.
struct RootView: View {
    let graph: AppGraph
    @Environment(\.scenePhase) private var scenePhase
    @State private var signInModel: SignInViewModel

    init(graph: AppGraph) {
        self.graph = graph
        _signInModel = State(initialValue: SignInViewModel(auth: graph.auth))
    }

    private var model: SessionModel { graph.model }

    var body: some View {
        ZStack {
            // Kept in place under the sign-in screen, so the open chat and its draft survive an ended sign-in.
            stage
                .disabled(model.showsSignIn)
                .allowsHitTesting(!model.showsSignIn)
                .accessibilityHidden(model.showsSignIn)
            if model.showsSignIn {
                SignInView(model: signInModel) { await model.signedIn($0) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground), ignoresSafeAreaEdges: .all)
            }
        }
        .background(SceneReader { graph.sceneCover.attach($0, isActive: $0.activationState == .foregroundActive) })
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: graph.enterForeground()
            case .background: graph.enterBackground()
            default: break  // Inactive: covered for a moment, or on the way to one of the others.
            }
        }
        .onChange(of: model.notice, initial: true) { _, notice in
            if let notice { signInModel.show(notice) }
        }
        .onChange(of: signInModel.state) { _, state in
            if state == .signingIn { model.signInStarted() }
        }
    }

    @ViewBuilder
    private var stage: some View {
        switch model.stage {
        case .signedOut:
            Color.clear
        case let .settingUp(sub):
            if model.runsSetup {
                SetupKeysView(model: SetupKeysViewModel(registration: graph.registration, tokens: graph.session)) {
                    graph.finishSetup(sub: sub)
                }
            }
        case .ready:
            if let messaging = graph.messaging { conversations(messaging) }
        case .keysUnavailable:
            ErrorStateView(title: SetupCompletion.keyErrorTitle, message: SetupCompletion.keyErrorMessage)
        case .storageUnavailable:
            ErrorStateView(title: LaunchFailure.storage.title, message: LaunchFailure.storage.message)
        }
    }

    private func conversations(_ messaging: MessagingGraph) -> some View {
        ConversationListView(
            lookup: messaging.lookup,
            messaging: messaging.messaging,
            keyChangeLog: messaging.keyChangeLog,
            repository: graph.messages,
            mySub: messaging.mySub,
            unopened: graph.store.unopened,
            expiry: graph.store.expiry,
            tokens: graph.session,
            signedInAgain: model.signedInAgainCount,
            isAppInFront: { [weak model] in model?.isStageInFront ?? false },
            // Weak, so that the screen does not keep a signed-out graph alive.
            signOut: { [weak graph] in try await graph?.signOut() })
    }
}

/// Reports the window scene the view is in, as soon as it is in one.
private struct SceneReader: UIViewRepresentable {
    let onScene: (UIWindowScene) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onScene = onScene
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {}

    final class ReaderView: UIView {
        var onScene: (UIWindowScene) -> Void = { _ in }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { onScene(scene) }
        }
    }
}
