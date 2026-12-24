import SwiftUI
import UIKit

/// Something that can hide a whole scene.
@MainActor
protocol ContentCover: AnyObject {
    /// Covers the scene before returning. Does nothing when it is already covered.
    func show(_ lock: AppLock)
    func hide()
}

/// Shows the lock screen in its own window over everything else in the scene, including sheets and alerts.
@MainActor
final class CoverWindowPresenter: ContentCover {
    private let scene: UIWindowScene
    private var cover: UIWindow?
    private weak var appKeyWindow: UIWindow?

    init(scene: UIWindowScene) {
        self.scene = scene
    }

    /// Covers the scene before returning, so the app switcher's picture, taken next, shows the cover.
    func show(_ lock: AppLock) {
        guard cover == nil else { return }
        appKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .systemBackground
        window.accessibilityViewIsModal = true
        window.rootViewController = UIHostingController(rootView: LockScreenView(lock: lock))
        UIView.performWithoutAnimation {
            // The keyboard has a window of its own above this one, so it has to go.
            scene.windows.forEach { $0.endEditing(true) }
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }
        cover = window
        // Moves VoiceOver off the covered content.
        UIAccessibility.post(notification: .screenChanged, argument: window)
    }

    func hide() {
        guard let cover else { return }
        let wasKey = cover.isKeyWindow
        cover.isHidden = true
        cover.windowScene = nil
        self.cover = nil
        // At launch the cover can go up before the app's window has been key.
        if wasKey { (appKeyWindow ?? scene.frontAppWindow)?.makeKey() }
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }
}
