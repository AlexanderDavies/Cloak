import SwiftUI
import Testing
import UIKit
import Vision
@testable import Cloak

/// Shows a screen in a window of its own.
@MainActor
struct TestWindow {
    private let window: UIWindow

    /// - Parameter size: by default the whole screen's.
    init(_ root: some View, textSize: UIContentSizeCategory = .large, size: CGSize? = nil) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        if let size { window.frame.size = size }
        window.traitOverrides.preferredContentSizeCategory = textSize
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        window.layoutIfNeeded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        window.windowScene = nil
    }

    /// What a finger touches at this height above the window's lower edge, in the middle.
    func touched(above bottom: CGFloat) -> UIView? {
        window.hitTest(CGPoint(x: window.bounds.midX, y: window.bounds.maxY - bottom), with: nil)
    }

    /// Taps the list's first row.
    func openFirstConversation() async throws {
        let list = try await shown(UICollectionView.self)
        let row = try await shown(UICollectionViewCell.self)
        list.delegate?.collectionView?(list, didSelectItemAt: try #require(list.indexPath(for: row)))
    }

    /// Goes back to the screen before, as the back button does. Returns while the screens still move.
    func goBack() async throws {
        try #require(navigation).popViewController(animated: true)
    }

    /// Returns once this many screens are on the navigation stack and none moves.
    func untilTransitionEnds(screens: Int) async throws {
        try await untilDrawn("\(screens) screens at rest") {
            navigation?.viewControllers.count == screens && !isInTransition
        }
    }

    /// Whether a screen is sliding in or out.
    var isInTransition: Bool { navigation?.transitionCoordinator != nil }

    private var navigation: UINavigationController? {
        func search(_ controller: UIViewController?) -> UINavigationController? {
            if let navigation = controller as? UINavigationController { return navigation }
            return controller?.children.lazy.compactMap(search).first
        }
        return search(window.rootViewController)
    }

    func pullDown() async throws {
        try await shown(UIRefreshControl.self).sendActions(for: .valueChanged)
    }

    /// The first view of a kind, as soon as a frame has it: SwiftUI can start a screen's task before its views exist.
    /// Gives up when the test's time is over.
    func shown<V: UIView>(_ type: V.Type) async throws -> V {
        while true {
            if let view = first(type) { return view }
            try Task.checkCancellation()
            await NextFrame().wait()
        }
    }

    /// The alert with this title, once it is fully on the screen.
    func alert(_ title: String) async throws -> UIAlertController {
        var shown: UIAlertController? {
            let alert = window.rootViewController?.presentedViewController as? UIAlertController
            return alert?.title == title && alert?.isBeingPresented == false ? alert : nil
        }
        try await untilDrawn("the alert \"\(title)\"") { shown != nil }
        return try #require(shown)
    }

    /// Taps a button of `alert` and returns when the alert has gone. This is what UIKit calls for a tap; it has no
    /// public name.
    func tap(_ title: String, in alert: UIAlertController) async throws {
        let dismiss = Selector(("_dismissWithAction:"))
        try #require(alert.responds(to: dismiss))
        alert.perform(dismiss, with: try #require(alert.actions.first { $0.title == title }))
        try await untilDrawn("the screen without the alert") {
            window.rootViewController?.presentedViewController !== alert
        }
    }

    /// The text on the screen from top to bottom, read from its pixels, once it has every one of `phrases`. Lines are
    /// joined with spaces, so where they wrap does not matter. After `readings` attempts it throws ``NotOnScreen``.
    func text(showing phrases: String..., readings: Int = 15) async throws -> String {
        var lastRead = ""
        for _ in 1...readings {
            try Task.checkCancellation()
            await NextFrame().wait()
            do {
                lastRead = try await Self.recognise(try #require(image().cgImage))
            } catch {
                lastRead = "Vision failed: \(error)"
            }
            if phrases.allSatisfy(lastRead.contains) { return lastRead }
        }
        throw NotOnScreen(missing: phrases.filter { !lastRead.contains($0) }, lastRead: lastRead)
    }

    /// Returns between two frames, once one was drawn that meets the condition. Real changes come between frames too,
    /// and SwiftUI can treat one made while it draws a frame differently. After `frames` it throws ``NotDrawn``.
    func untilDrawn(_ what: String, frames: Int = 600, _ condition: () -> Bool) async throws {
        for _ in 1...frames {
            try Task.checkCancellation()
            await NextFrame().wait()
            await RunLoopIdle.wait()
            if condition() { return }
        }
        throw NotDrawn(what: what)
    }

    /// What VoiceOver finds on the screen. SwiftUI builds its accessibility elements only when something asks for them.
    func accessibilityLabels() -> [String] {
        func labels(of element: NSObject) -> [String] {
            let children = (element.accessibilityElements ?? []).compactMap { $0 as? NSObject }
            let subviews = (element as? UIView)?.subviews ?? []
            return [element.accessibilityLabel].compactMap { $0 } + (children + subviews).flatMap(labels)
        }
        return labels(of: window)
    }

    /// The first element VoiceOver finds with this label.
    func accessibilityElement(labelled label: String) -> NSObject? {
        func search(_ element: NSObject) -> NSObject? {
            if element.accessibilityLabel == label { return element }
            let children = (element.accessibilityElements ?? []).compactMap { $0 as? NSObject }
            let subviews = (element as? UIView)?.subviews ?? []
            return (children + subviews).lazy.compactMap(search).first
        }
        return search(window)
    }

    private func image() -> UIImage {
        UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    /// Off the main actor, which other suites need meanwhile.
    private nonisolated static func recognise(_ image: CGImage) async throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        // The origin is at the bottom left.
        return (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ")
    }

    /// Every view of a kind, each before the ones in it and after it.
    func all<V: UIView>(_ type: V.Type) -> [V] {
        func search(_ view: UIView) -> [V] { [view as? V].compactMap { $0 } + view.subviews.flatMap(search) }
        return search(window)
    }

    func first<V: UIView>(_ type: V.Type) -> V? {
        func search(_ view: UIView) -> V? {
            if let match = view as? V { return match }
            for subview in view.subviews {
                if let match = search(subview) { return match }
            }
            return nil
        }
        return search(window)
    }
}

struct NotOnScreen: Error, CustomStringConvertible {
    let missing: [String]
    let lastRead: String

    var description: String { "Not on the screen: \(missing). Last read: \"\(lastRead)\"" }
}

struct NotDrawn: Error, CustomStringConvertible {
    let what: String

    var description: String { "Never drawn: \(what)" }
}

/// Waits until the main run loop has done its work, drawing included, and goes to sleep.
@MainActor
private enum RunLoopIdle {
    static func wait() async {
        await withCheckedContinuation { continuation in
            let observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue, false, .max) { _, _ in continuation.resume() }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }
}

/// Waits for the screen's next frame.
@MainActor
private final class NextFrame: NSObject {
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        let link = CADisplayLink(target: self, selector: #selector(drawn))
        await withCheckedContinuation { continuation in
            waiter = continuation
            link.add(to: .main, forMode: .common)
        }
        link.invalidate()
    }

    @objc private func drawn() {
        waiter?.resume()
        waiter = nil
    }
}
