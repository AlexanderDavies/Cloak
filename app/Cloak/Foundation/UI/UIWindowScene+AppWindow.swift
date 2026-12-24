import UIKit

extension UIWindowScene {
    /// The app's own front window: a visible one at the normal level, so never the cover, an alert or the keyboard. The
    /// key window wins, because `windows` says nothing about the order within a level.
    var frontAppWindow: UIWindow? {
        let appWindows = windows.filter { !$0.isHidden && $0.windowLevel == .normal }
        return appWindows.first(where: \.isKeyWindow) ?? appWindows.last
    }
}
