import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The gear, its menu and the alerts on the real conversation list. Opening a menu from code needs iOS 17.4.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct SignOutScreenTests {
    private let confirmationTitle = "Sign out of Cloak?"
    private let failureTitle = "Couldn't sign out"

    @Test func gear_isLabelledSettings_rightOfNewConversation() async throws {
        let window = try listWindow(FakeSignOut())
        defer { window.close() }

        let buttons = try await window.trailingBarButtons(count: 2)

        #expect(buttons.map(\.label) == ["New conversation", "Settings"])
    }

    @available(iOS 17.4, *)
    @Test("spec:sign-in-session/sign-out-is-the-last-menu-option")
    func settingsMenu_endsWithSignOut_asDestructive() async throws {
        let window = try listWindow(FakeSignOut())
        defer { window.close() }

        let last = try #require(try await window.openMenu().last)

        #expect(last.title == "Sign Out")
        #expect(last.attributes == .destructive)
    }

    @available(iOS 17.4, *)
    @Test("spec:sign-in-session/sign-out-asks-first")
    func signOutTapped_asksFirst_andCancelChangesNothing() async throws {
        let signOut = FakeSignOut()
        let window = try listWindow(signOut)
        defer { window.close() }

        try await window.choose("Sign Out")
        let alert = try await window.alert(confirmationTitle)

        #expect(alert.message == "Your messages will be deleted from this iPhone and can't be recovered. "
            + "Messages sent to you while you're signed out can't be read later.")
        #expect(alert.actions.count == 2)
        #expect(alert.actions.first { $0.title == "Cancel" }?.style == .cancel)
        #expect(alert.actions.first { $0.title == "Sign Out" }?.style == .destructive)

        try await window.tap("Cancel", in: alert)
        #expect(signOut.calls.isEmpty)

        // Only the second time round does anything happen, and only once.
        try await window.choose("Sign Out")
        try await window.tap("Sign Out", in: window.alert(confirmationTitle))
        await signOut.calls.wait(for: 1)
        #expect(signOut.calls.count == 1)
    }

    /// The question covers the list, so a notice that comes meanwhile is not told yet.
    @available(iOS 17.4, *)
    @Test func signOutQuestionOverTheList_leavesUnopenedMessagesUntold() async throws {
        let test = try MessagingScenario()
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        try await window.choose("Sign Out")
        let alert = try await window.alert(confirmationTitle)

        try test.receiveUnopenable("b1")
        await test.pass(.seconds(3))
        #expect(try test.untoldIds() == ["b1"])

        try await window.tap("Cancel", in: alert)
        _ = try await window.text(showing: "1 message couldn't be opened")
        await test.pass(.seconds(1))
        #expect(try test.untoldIds().isEmpty)
    }

    /// Until the sign-out is over the list still shows, but it writes nothing any more.
    @available(iOS 17.4, *)
    @Test func signingOut_leavesTheShownMessageUntold() async throws {
        let test = try MessagingScenario()
        let signOut = HeldSignOut()
        let window = try TestWindow(test.makeListView(signOut: signOut.run))
        defer { window.close() }
        try test.receiveUnopenable("b1")
        _ = try await window.text(showing: "1 message couldn't be opened")

        try await window.choose("Sign Out")
        try await window.tap("Sign Out", in: window.alert(confirmationTitle))
        await signOut.calls.wait(for: 1)
        try await window.untilDrawn("the list behind") { true }
        await test.pass(.seconds(3))

        #expect(try test.untoldIds() == ["b1"])
        #expect(try test.confirmations.pendingIds().isEmpty)
        signOut.finish()
    }

    @available(iOS 17.4, *)
    @Test func failedSignOut_saysSo_andCanBeTriedAgain() async throws {
        let signOut = FakeSignOut(failures: 1)
        let window = try listWindow(signOut)
        defer { window.close() }

        try await window.choose("Sign Out")
        try await window.tap("Sign Out", in: window.alert(confirmationTitle))
        let failure = try await window.alert(failureTitle)

        #expect(failure.message == "Your messages are still on this iPhone. Try again.")
        #expect(failure.actions.map(\.title) == ["OK"])
        #expect(signOut.calls.count == 1)

        try await window.tap("OK", in: failure)
        try await window.choose("Sign Out")
        try await window.tap("Sign Out", in: window.alert(confirmationTitle))
        await signOut.calls.wait(for: 2)
        #expect(signOut.calls.count == 2)
    }

    private func listWindow(_ signOut: FakeSignOut) throws -> TestWindow {
        try TestWindow(MessagingScenario().makeListView(signOut: signOut.run))
    }
}

/// A sign-out that lasts until the test ends it.
@MainActor private final class HeldSignOut {
    let calls = EventCount()
    private var waiter: CheckedContinuation<Void, Never>?

    func run() async throws {
        await withCheckedContinuation { continuation in
            waiter = continuation
            calls.record()
        }
    }

    func finish() { waiter?.resume() }
}

private extension TestWindow {
    /// The navigation bar's right-hand buttons as VoiceOver finds them, from left to right.
    func trailingBarButtons(count: Int) async throws -> [(label: String, x: CGFloat)] {
        let bar = try await shown(UINavigationBar.self)
        // SwiftUI gives its bar buttons their labels only while an assistive technology or UI automation runs.
        let automation = try AccessibilitySwitch(turningOn: .automation)
        defer { automation.turnOff() }
        func buttons() -> [(label: String, x: CGFloat)] {
            (bar.topItem?.trailingItemGroups ?? []).flatMap(\.barButtonItems)
                .flatMap { $0.customView?.accessibilityElements ?? [] }
                .compactMap { $0 as? NSObject }
                .compactMap { element in element.accessibilityLabel.map { ($0, element.accessibilityFrame.minX) } }
                .sorted { $0.1 < $1.1 }
        }
        try await untilDrawn("\(count) labelled buttons") { buttons().count == count }
        return buttons()
    }

    /// Opens the only menu in the navigation bar. SwiftUI fills it in then.
    @available(iOS 17.4, *)
    func openMenu() async throws -> [UIAction] {
        let button = try await shown(UIButton.self)
        button.performPrimaryAction()
        try await untilDrawn("the menu's options") { button.menu?.children.isEmpty == false }
        return try #require(button.menu).children.compactMap { $0 as? UIAction }
    }

    @available(iOS 17.4, *)
    func choose(_ title: String) async throws {
        let option = try #require(try await openMenu().first { $0.title == title })
        first(UIButton.self)?.contextMenuInteraction?.dismissMenu()
        option.performWithSender(nil, target: nil)
    }
}
