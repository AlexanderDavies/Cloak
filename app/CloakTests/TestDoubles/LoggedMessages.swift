import Foundation
import OSLog
@testable import Cloak

/// Messages the app logged since `start`, in every category and at any level unless one is given. Other suites log at
/// the same time.
func logged(category: String? = nil, level: OSLogEntryLog.Level? = nil, since start: Date) throws -> [String] {
    let store = try OSLogStore(scope: .currentProcessIdentifier)
    return try store.getEntries(at: store.position(date: start))
        .compactMap { $0 as? OSLogEntryLog }
        .filter { $0.subsystem == Log.subsystem }
        .filter { (category == nil || $0.category == category) && (level == nil || $0.level == level) }
        .map(\.composedMessage)
}
