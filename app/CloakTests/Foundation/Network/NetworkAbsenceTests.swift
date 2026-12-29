import Testing
@testable import Cloak

/// The network's reports, and which of them are a return.
@Suite struct NetworkAbsenceTests {
    @Test(arguments: [
        ([true], [false]),
        ([false], [false]),
        ([false, true], [false, true]),
        ([true, false, true], [false, false, true]),
        ([false, false, true, true], [false, false, true, false]),
        ([false, true, false, true], [false, true, false, true])
    ])
    func onlyAUsableNetworkAfterNone_isAReturn(reports: [Bool], returns: [Bool]) {
        var absence = NetworkAbsence()

        #expect(reports.map { absence.hasEnded(isUsable: $0) } == returns)
    }
}
