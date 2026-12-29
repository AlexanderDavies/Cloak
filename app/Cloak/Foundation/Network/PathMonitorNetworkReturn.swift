import Foundation
import Network
import os

/// Real `NetworkReturn` over `NWPathMonitor` (platform edge; excluded from coverage).
struct PathMonitorNetworkReturn: NetworkReturn {
    func returns() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            // The first report says how the network is, so it is a return only after one that says it is away.
            let isAway = OSAllocatedUnfairLock(initialState: false)
            monitor.pathUpdateHandler = { path in
                let isUsable = path.status == .satisfied
                let hasReturned = isAway.withLock { isAway in
                    defer { isAway = !isUsable }
                    return isAway && isUsable
                }
                if hasReturned { continuation.yield() }
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.cloak.app.network-return"))
        }
    }
}
