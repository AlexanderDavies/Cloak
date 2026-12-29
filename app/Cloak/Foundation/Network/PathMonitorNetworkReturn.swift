import Foundation
import Network
import os

/// Real `NetworkReturn` over `NWPathMonitor` (platform edge; excluded from coverage).
struct PathMonitorNetworkReturn: NetworkReturn {
    func returns() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            let absence = OSAllocatedUnfairLock(initialState: NetworkAbsence())
            monitor.pathUpdateHandler = { path in
                let isUsable = path.status == .satisfied
                if absence.withLock({ $0.hasEnded(isUsable: isUsable) }) { continuation.yield() }
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.cloak.app.network-return"))
        }
    }
}
