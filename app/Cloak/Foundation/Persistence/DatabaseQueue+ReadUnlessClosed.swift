import GRDB

extension DatabaseQueue {
    /// Reads, or throws when the queue is closed. Use it instead of `read`, which crashes on a closed queue in GRDB
    /// 6.24.1: a sign-out closes the queue while a sync or a screen can still be about to read.
    ///
    /// A queue runs one access at a time, so nothing changes during the block, as with `read`. Unlike `read`, this does
    /// not stop the block from writing: it must only read.
    func readUnlessClosed<T>(_ value: (Database) throws -> T) throws -> T {
        try unsafeRead(value)
    }
}
