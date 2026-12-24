import os
@testable import Cloak

/// An in-memory ``DeviceOwnerStore`` whose reads and writes can be made to fail as a broken database does.
final class FakeDeviceOwnerStore: DeviceOwnerStore {
    struct Broken: Error {}

    private struct State {
        var owner: String?
        var readsFail = false
        var writesFail = false
    }

    private let state: OSAllocatedUnfairLock<State>

    init(owner: String? = nil) {
        state = OSAllocatedUnfairLock(initialState: State(owner: owner))
    }

    var recorded: String? { state.withLock { $0.owner } }

    func failReads() { state.withLock { $0.readsFail = true } }
    func failWrites() { state.withLock { $0.writesFail = true } }

    func owner() throws -> String? {
        try state.withLock {
            guard !$0.readsFail else { throw Broken() }
            return $0.owner
        }
    }

    func setOwner(_ sub: String) throws {
        try state.withLock {
            guard !$0.writesFail else { throw Broken() }
            $0.owner = sub
        }
    }
}
