import Foundation
import Testing

/// Tells this process that an accessibility feature such as VoiceOver is on. There is no public way to do this.
@MainActor
struct AccessibilitySwitch {
    private let isOn: @convention(c) () -> Int32
    private let setOn: @convention(c) (Int32) -> Void
    private let before: Int32

    init() throws {
        let library = try #require(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        let getter = try #require(dlsym(library, "_AXSApplicationAccessibilityEnabled"))
        let setter = try #require(dlsym(library, "_AXSApplicationAccessibilitySetEnabled"))
        isOn = unsafeBitCast(getter, to: (@convention(c) () -> Int32).self)
        setOn = unsafeBitCast(setter, to: (@convention(c) (Int32) -> Void).self)
        before = isOn()
    }

    func turnOn() { setOn(1) }

    func restore() { setOn(before) }
}
