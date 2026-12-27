import Foundation
import Testing

/// Turns on what makes SwiftUI treat the app as used through VoiceOver or UI automation. There is no public switch.
/// The setting belongs to the simulator, which stores it: suites that run meanwhile see it too, and it stays on until
/// ``turnOff()``.
struct AccessibilitySwitch: Sendable {
    enum Setting {
        case application, automation

        fileprivate var symbols: (getter: String, setter: String) {
            switch self {
            case .application: ("_AXSApplicationAccessibilityEnabled", "_AXSApplicationAccessibilitySetEnabled")
            case .automation: ("_AXSAutomationEnabled", "_AXSSetAutomationEnabled")
            }
        }
    }

    private typealias Getter = @convention(c) () -> Int32
    private typealias Setter = @convention(c) (Int32) -> Void
    private let set: Setter

    init(turningOn setting: Setting) throws {
        let library = try #require(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let get = unsafeBitCast(try #require(dlsym(library, setting.symbols.getter)), to: Getter.self)
        set = unsafeBitCast(try #require(dlsym(library, setting.symbols.setter)), to: Setter.self)
        set(1)
        try #require(get() != 0, "The accessibility setting did not turn on")
    }

    /// Not back to the value before: a run that crashed may have left it on.
    func turnOff() { set(0) }
}
