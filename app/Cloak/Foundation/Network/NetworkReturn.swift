/// Tells when the device's network comes back.
protocol NetworkReturn: Sendable {
    /// A value each time the network comes back after having been away, from now on, until the listener stops.
    func returns() -> AsyncStream<Void>
}
