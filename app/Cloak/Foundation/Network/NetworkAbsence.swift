/// Decides from one report after another whether the network has come back.
struct NetworkAbsence {
    private var isAway = false

    /// Whether this report is a return. The first report only says how the network is, so a return needs an earlier one
    /// that says it is away.
    mutating func hasEnded(isUsable: Bool) -> Bool {
        defer { isAway = !isUsable }
        return isAway && isUsable
    }
}
