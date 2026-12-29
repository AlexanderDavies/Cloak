import Testing
@testable import Cloak

@Suite struct WebSocketTransportErrorTests {
    /// 1009 is a frame that is too large, 4500 the server's own. 1005 stands for a frame without a code, and for codes
    /// that URLSession does not know.
    @Test(arguments: [1000, 1005, 1008, 1009, 1011, 3000, 4500])
    func closeFrame_isTheServersDoing(code: Int) {
        #expect(WebSocketTransportError(closeCode: code) == .closedByServer)
    }

    /// 0, 1006 and 1015 mean that no close frame came.
    @Test(arguments: [0, 1001, 1006, 1012, 1015, 4503])
    func goingAwayRestartOrNoFrame_isNot(code: Int) {
        #expect(WebSocketTransportError(closeCode: code) == nil)
    }
}
