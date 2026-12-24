import Observation
import UIKit

/// Keeps the cover over a scene whenever ``SessionModel/hidesContent`` is true, and tells ``AppLock`` when the scene
/// comes and goes. It listens to UIKit directly, because the cover must be up before the notification returns: iOS
/// takes the app switcher's picture straight after.
@MainActor
final class SceneCover {
    private let model: SessionModel
    private let lock: AppLock
    private let notifications: NotificationCenter
    private let makeCover: (UIWindowScene) -> any ContentCover
    private weak var scene: UIWindowScene?
    private var cover: (any ContentCover)?

    init(model: SessionModel, lock: AppLock, notifications: NotificationCenter,
         makeCover: @escaping (UIWindowScene) -> any ContentCover) {
        self.model = model
        self.lock = lock
        self.notifications = notifications
        self.makeCover = makeCover
        coverWhenNeeded()
    }

    /// Takes over `scene`, covering it at once if needed. iOS can replace the app's scene while the app runs.
    func attach(_ scene: UIWindowScene, isActive: Bool) {
        guard scene !== self.scene else { return }
        notifications.removeObserver(self)
        cover?.hide()
        self.scene = scene
        cover = makeCover(scene)
        observe(UIScene.willDeactivateNotification, #selector(willDeactivate))
        observe(UIScene.didEnterBackgroundNotification, #selector(didEnterBackground))
        observe(UIScene.didActivateNotification, #selector(didActivate))
        if isActive { didActivate() } else { update() }
    }

    private func observe(_ name: Notification.Name, _ action: Selector) {
        notifications.addObserver(self, selector: action, name: name, object: scene)
    }

    @objc private func willDeactivate() {
        lock.willDeactivate()
        update()
    }

    @objc private func didEnterBackground() {
        lock.didEnterBackground()
        update()
    }

    @objc private func didActivate() {
        lock.didActivate()
        update()
        Task { await lock.promptIfNeeded() }
    }

    private func update() {
        if model.hidesContent { cover?.show(lock) } else { cover?.hide() }
    }

    /// Follows changes that come from elsewhere: the launch finishing, the app locking behind a cover that is already
    /// up, or the owner being confirmed.
    private func coverWhenNeeded() {
        withObservationTracking {
            _ = (model.hidesContent, lock.isLocked)
        } onChange: { [weak self] in
            // Called before the value changes, so look again afterwards.
            Task { @MainActor in
                self?.update()
                self?.coverWhenNeeded()
            }
        }
    }
}
