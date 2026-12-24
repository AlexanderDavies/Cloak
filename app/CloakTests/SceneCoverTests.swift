import Foundation
import Observation
import Testing
import UIKit
@testable import Cloak

/// The scene's life driving the lock and the cover, through a notification centre of its own.
@Suite(.timeLimit(.minutes(1))) @MainActor struct SceneCoverTests {
    @Observable
    final class FakeContentCover: ContentCover {
        private(set) var isShown = false
        /// Whether the app was locked when the cover was last shown.
        private(set) var sawLock = false

        func show(_ lock: AppLock) {
            isShown = true
            sawLock = lock.isLocked
        }

        func hide() { isShown = false }
    }

    private let scene: UIWindowScene
    private let notifications = NotificationCenter()
    private let cover = FakeContentCover()
    private let saved = AuthTokens.fake(sub: "alice")

    init() throws {
        scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    }

    private func sceneCover(_ app: SessionScenario) -> SceneCover {
        SceneCover(model: app.model, lock: app.lock, notifications: notifications) { [cover] _ in cover }
    }

    private func post(_ name: Notification.Name) {
        notifications.post(name: name, object: scene)
    }

    @Test func attached_beforeLaunchIsDone_covers_evenWhenActive() async {
        let app = SessionScenario()
        let sceneCover = sceneCover(app)

        sceneCover.attach(scene, isActive: true)
        #expect(cover.isShown)
        await app.model.launch()
        await waitUntil { !cover.isShown }

        #expect(app.model.showsSignIn)
    }

    @Test func leaving_coversBeforeTheNotificationReturns() async {
        let app = SessionScenario()
        await app.model.launch()
        let sceneCover = sceneCover(app)
        sceneCover.attach(scene, isActive: true)
        #expect(!cover.isShown)

        post(UIScene.willDeactivateNotification)
        #expect(cover.isShown)
        post(UIScene.didEnterBackgroundNotification)
        #expect(cover.isShown)
        post(UIScene.didActivateNotification)

        #expect(!cover.isShown)
    }

    @Test func launchWithSavedSignIn_staysCovered_untilTheOwnerIsConfirmed() async {
        let app = SessionScenario(saved: saved, owners: FakeDeviceOwnerStore(owner: "alice"))
        app.authenticator.answer = nil
        let sceneCover = sceneCover(app)
        sceneCover.attach(scene, isActive: false)
        await app.model.launch()

        post(UIScene.didActivateNotification)
        await app.authenticator.waitForPrompts(1)
        #expect(cover.isShown)
        app.authenticator.finish(prompt: 1, confirmed: true)
        await waitUntil { !cover.isShown }

        #expect(!app.lock.isLocked)
    }

    /// The scene can be active before the saved sign-in has been read, so no activation follows the lock.
    @Test func lockedWhileCovered_showsTheCoverAgain() async {
        let app = SessionScenario()
        app.authenticator.answer = false
        let sceneCover = sceneCover(app)
        sceneCover.attach(scene, isActive: true)
        #expect(cover.isShown)
        #expect(!cover.sawLock)
        app.lock.isSignedIn = true

        app.lock.lockAtLaunch()
        await waitUntil { cover.sawLock }

        #expect(cover.isShown)
    }

    @Test func longAbsence_neverUncovers_andPromptsOnce() async {
        let app = SessionScenario(saved: saved, owners: FakeDeviceOwnerStore(owner: "alice"))
        await app.model.launch()
        await app.activate(app.lock)
        let sceneCover = sceneCover(app)
        sceneCover.attach(scene, isActive: true)
        #expect(!cover.isShown)
        app.authenticator.answer = nil

        post(UIScene.willDeactivateNotification)
        post(UIScene.didEnterBackgroundNotification)
        app.clock.advance(by: .seconds(60))
        post(UIScene.didActivateNotification)

        #expect(cover.isShown)
        #expect(app.lock.isLocked)
        await app.authenticator.waitForPrompts(2)
        // The prompt itself makes the app inactive and active again.
        post(UIScene.willDeactivateNotification)
        app.authenticator.finish(prompt: 2, confirmed: true)
        post(UIScene.didActivateNotification)
        await waitUntil { !cover.isShown }
        #expect(app.authenticator.prompts == 2)
    }

    @Test func attachedTwice_forwardsEachChangeOnce() async {
        var covers = 0
        let app = SessionScenario()
        await app.model.launch()
        let sceneCover = SceneCover(model: app.model, lock: app.lock, notifications: notifications) { [cover] _ in
            covers += 1
            return cover
        }

        sceneCover.attach(scene, isActive: true)
        sceneCover.attach(scene, isActive: true)

        #expect(covers == 1)
        #expect(!cover.isShown)
    }

    @Test func otherScenesChanges_areIgnored() async {
        let app = SessionScenario()
        await app.model.launch()
        let sceneCover = sceneCover(app)
        sceneCover.attach(scene, isActive: true)

        notifications.post(name: UIScene.willDeactivateNotification, object: NSObject())

        #expect(!cover.isShown)
    }
}
