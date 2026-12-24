import Testing
import UIKit
@testable import Cloak

/// The cover in the test host's own scene. Each test runs without suspending, so no other test sees its windows.
@Suite(.serialized) @MainActor struct CoverWindowPresenterTests {
    private let scene: UIWindowScene
    private let appWindow: UIWindow
    private let field = UITextField(frame: CGRect(x: 0, y: 0, width: 200, height: 44))
    private let presenter: CoverWindowPresenter
    private let lock = AppLock(authenticator: FakeDeviceAuthenticator())

    init() throws {
        scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        appWindow = UIWindow(windowScene: scene)
        let content = UIViewController()
        appWindow.rootViewController = content
        appWindow.makeKeyAndVisible()
        content.view.addSubview(field)
        presenter = CoverWindowPresenter(scene: scene)
    }

    /// The window that gets a touch in the middle of the screen.
    private var touchedWindow: UIWindow? {
        let centre = CGPoint(x: appWindow.bounds.midX, y: appWindow.bounds.midY)
        return scene.windows
            .filter { !$0.isHidden }
            .sorted { $0.windowLevel > $1.windowLevel }
            .first { $0.hitTest(centre, with: nil) != nil }
    }

    private func tearDown() {
        presenter.hide()
        appWindow.isHidden = true
        appWindow.windowScene = nil
    }

    @Test("spec:app-lock/locked-content-cannot-be-reached")
    func shownCover_takesTouches_andIsModalForVoiceOver() throws {
        defer { tearDown() }
        let alert = UIWindow(windowScene: scene)
        alert.windowLevel = .alert
        alert.rootViewController = UIViewController()
        alert.isHidden = false
        defer { alert.windowScene = nil }

        presenter.show(lock)

        let cover = try #require(touchedWindow)
        #expect(cover !== appWindow)
        #expect(cover.windowLevel > .alert)
        #expect(cover.isKeyWindow)
        #expect(cover.accessibilityViewIsModal)
        #expect(cover.isOpaque)
        #expect(cover.backgroundColor?.cgColor.alpha == 1)
        #expect(cover.frame == scene.screen.bounds)
    }

    /// `accessibilityViewIsModal` is documented for sibling views only, so it says nothing about other windows.
    @Test("spec:app-lock/locked-content-cannot-be-reached")
    func shownCover_hidesEveryOtherWindowFromVoiceOver_andHideRestoresThem() throws {
        defer { tearDown() }
        let alert = UIWindow(windowScene: scene)
        alert.windowLevel = .alert
        alert.isHidden = false
        let alreadyHidden = UIWindow(windowScene: scene)
        alreadyHidden.isHidden = false
        alreadyHidden.accessibilityElementsHidden = true
        defer { [alert, alreadyHidden].forEach { $0.windowScene = nil } }

        presenter.show(lock)

        let cover = try #require(touchedWindow)
        #expect(scene.windows.filter { !$0.accessibilityElementsHidden } == [cover])

        presenter.hide()

        #expect(!appWindow.accessibilityElementsHidden)
        #expect(!alert.accessibilityElementsHidden)
        #expect(alreadyHidden.accessibilityElementsHidden)
    }

    @Test("spec:app-lock/locked-content-cannot-be-reached")
    func windowAppearingWhileCovered_isHiddenFromVoiceOver_untilUncovered() {
        defer { tearDown() }
        presenter.show(lock)
        let later = UIWindow(windowScene: scene)
        defer { later.windowScene = nil }

        later.isHidden = false
        #expect(later.accessibilityElementsHidden)
        // Appearing again must not take the hidden value for the window's own.
        later.isHidden = true
        later.isHidden = false
        presenter.hide()
        #expect(!later.accessibilityElementsHidden)

        later.isHidden = true
        later.isHidden = false
        #expect(!later.accessibilityElementsHidden)
    }

    @Test func coverBecomingTheLockScreen_isAnnouncedOnce() throws {
        defer { tearDown() }
        let announced = Announcements()
        let presenter = CoverWindowPresenter(scene: scene) { announced.windows.append($0) }
        defer { presenter.hide() }
        lock.isSignedIn = true

        presenter.show(lock)
        #expect(announced.windows.count == 1)
        lock.lockAtLaunch()
        presenter.show(lock)
        presenter.show(lock)

        #expect(announced.windows.count == 2)
        #expect(try #require(announced.windows.last) === touchedWindow)
    }

    @Test func hide_restoresTheAppsKeyWindow_andRemovesTheCover() {
        defer { tearDown() }
        let windows = scene.windows.count

        presenter.show(lock)
        presenter.hide()

        #expect(appWindow.isKeyWindow)
        #expect(scene.windows.count == windows)
    }

    @Test func shownTwice_addsOneCover_andHideStillRestores() {
        defer { tearDown() }
        let windows = scene.windows.count

        presenter.show(lock)
        presenter.show(lock)
        #expect(scene.windows.count == windows + 1)
        presenter.hide()

        #expect(scene.windows.count == windows)
        #expect(appWindow.isKeyWindow)
    }

    @Test func hiddenThenShown_coversAgain() {
        defer { tearDown() }

        presenter.show(lock)
        presenter.hide()
        presenter.show(lock)

        #expect(touchedWindow !== appWindow)
        #expect(!appWindow.isKeyWindow)
    }

    /// At launch the cover can be up before the app's own window is.
    @Test func anotherWindowKeyWhileCovered_hide_leavesItKey() {
        defer { tearDown() }
        presenter.show(lock)
        let later = UIWindow(windowScene: scene)
        later.rootViewController = UIViewController()
        later.makeKeyAndVisible()
        defer { later.windowScene = nil }

        presenter.hide()

        #expect(later.isKeyWindow)
    }

    /// At launch the cover goes up before the app's window has ever been key.
    @Test func noKeyWindowWhenCovered_hide_makesTheFrontAppWindowKey() {
        defer { tearDown() }
        let hidden = scene.windows.filter { !$0.isHidden }
        hidden.forEach { $0.isHidden = true }
        defer { hidden.filter { $0 !== appWindow }.forEach { $0.isHidden = false } }
        #expect(scene.keyWindow == nil)
        presenter.show(lock)
        #expect(scene.frontAppWindow == nil)
        let launched = UIWindow(windowScene: scene)
        launched.isHidden = false
        let panel = UIWindow(windowScene: scene)
        panel.windowLevel = .statusBar
        panel.isHidden = false
        defer { [launched, panel].forEach { $0.windowScene = nil } }

        presenter.hide()

        #expect(launched.isKeyWindow)
    }

    @Test func frontAppWindow_amongSeveral_isTheLastShown() {
        defer { tearDown() }
        let other = UIWindow(windowScene: scene)
        let hidden = UIWindow(windowScene: scene)
        defer { [other, hidden].forEach { $0.windowScene = nil } }

        other.makeKeyAndVisible()
        #expect(scene.frontAppWindow === other)
        appWindow.makeKeyAndVisible()

        #expect(scene.frontAppWindow === appWindow)
    }

    @Test func frontAppWindow_whileCovered_isTheAppsOwn() {
        defer { tearDown() }

        presenter.show(lock)

        #expect(scene.keyWindow !== appWindow)
        #expect(scene.frontAppWindow === appWindow)
    }

    @Test func showingTheCover_endsEditing() {
        defer { tearDown() }
        field.text = "an unsent draft"
        #expect(field.becomeFirstResponder())

        presenter.show(lock)

        #expect(!field.isFirstResponder)
        #expect(field.text == "an unsent draft")
    }
}

@MainActor
private final class Announcements {
    var windows: [UIWindow?] = []
}
