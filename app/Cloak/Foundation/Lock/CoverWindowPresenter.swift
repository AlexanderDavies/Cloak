import SwiftUI
import UIKit

/// Something that can hide a whole scene.
@MainActor
protocol ContentCover: AnyObject {
    /// Covers the scene before returning. Call it again when the app locks while covered, so VoiceOver hears of it.
    func show(_ lock: AppLock)
    func hide()
}

/// Shows the lock screen in its own window over everything else in the scene, including sheets and alerts.
@MainActor
final class CoverWindowPresenter: ContentCover {
    private let scene: UIWindowScene
    private var cover: UIWindow?
    private weak var appKeyWindow: UIWindow?
    private let notifications: NotificationCenter
    private let announce: (UIWindow?) -> Void
    /// The covered windows, each with the `accessibilityElementsHidden` it had before.
    private let covered = NSMapTable<UIWindow, NSNumber>.weakToStrongObjects()
    /// Whether VoiceOver was last told of the lock screen, rather than of the bare cover.
    private var hasAnnouncedLock = false

    /// - Parameters:
    ///   - notifications: where UIKit reports the scene's windows appearing.
    ///   - announce: tells VoiceOver that the screen has changed, and what to read.
    init(scene: UIWindowScene, notifications: NotificationCenter = .default,
         announce: @escaping (UIWindow?) -> Void = {
             UIAccessibility.post(notification: .screenChanged, argument: $0)
         }) {
        self.scene = scene
        self.notifications = notifications
        self.announce = announce
    }

    /// Covers the scene before returning, so the app switcher's picture, taken next, shows the cover.
    func show(_ lock: AppLock) {
        if let cover { return lockChanged(to: lock.isLocked, on: cover) }
        appKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .systemBackground
        // Only hides the window's sibling views, so the other windows are hidden from VoiceOver one by one.
        window.accessibilityViewIsModal = true
        window.rootViewController = UIHostingController(rootView: LockScreenView(lock: lock))
        UIView.performWithoutAnimation {
            // The keyboard has a window of its own above this one, so it has to go.
            scene.windows.forEach { $0.endEditing(true) }
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }
        cover = window
        scene.windows.forEach(hideFromVoiceOver)
        notifications.addObserver(
            self, selector: #selector(windowAppeared), name: UIWindow.didBecomeVisibleNotification, object: nil)
        hasAnnouncedLock = lock.isLocked
        // Moves VoiceOver off the covered content.
        announce(window)
    }

    func hide() {
        guard let cover else { return }
        notifications.removeObserver(self)
        for case let window as UIWindow in covered.keyEnumerator() {
            window.accessibilityElementsHidden = covered.object(forKey: window)?.boolValue ?? false
        }
        covered.removeAllObjects()
        let wasKey = cover.isKeyWindow
        cover.isHidden = true
        cover.windowScene = nil
        self.cover = nil
        // At launch the cover can go up before the app's window has been key.
        if wasKey { (appKeyWindow ?? scene.frontAppWindow)?.makeKey() }
        announce(nil)
    }

    /// The lock screen's title and button have joined a cover that VoiceOver took for an empty screen.
    private func lockChanged(to isLocked: Bool, on cover: UIWindow) {
        defer { hasAnnouncedLock = isLocked }
        guard isLocked, !hasAnnouncedLock else { return }
        cover.layoutIfNeeded()
        announce(cover)
    }

    @objc private func windowAppeared(_ notification: Notification) {
        guard let window = notification.object as? UIWindow else { return }
        hideFromVoiceOver(window)
    }

    private func hideFromVoiceOver(_ window: UIWindow) {
        guard window !== cover, window.windowScene === scene, covered.object(forKey: window) == nil else { return }
        covered.setObject(NSNumber(value: window.accessibilityElementsHidden), forKey: window)
        window.accessibilityElementsHidden = true
    }
}
