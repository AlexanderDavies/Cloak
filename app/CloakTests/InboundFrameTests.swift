import Foundation
import Testing
@testable import Cloak

@Suite struct InboundFrameTests {
    private static let messageId = "11111111-1111-1111-1111-111111111111"

    private func receiptText(outcome: String) -> String {
        #"{"type":"receipt","messageId":"\#(Self.messageId)","outcome":"\#(outcome)"}"#
    }

    @Test func receiptFixture_decodes() throws {
        let url = try #require(
            Bundle(for: BundleToken.self).url(forResource: "slice3-message-receipt", withExtension: "json"))

        let frame = try InboundFrame.decode(text: try String(contentsOf: url, encoding: .utf8))

        #expect(frame == .receipt(MessageReceipt(messageId: Self.messageId, outcome: .accepted)))
    }

    @Test(arguments: zip(
        ["recipientKeysChanged", "rejected"],
        [MessageReceipt.Outcome.recipientKeysChanged, .rejected]))
    func knownOutcome_decodes(wire: String, outcome: MessageReceipt.Outcome) throws {
        let frame = try InboundFrame.decode(text: receiptText(outcome: wire))

        #expect(frame == .receipt(MessageReceipt(messageId: Self.messageId, outcome: outcome)))
    }

    @Test func unknownOutcome_isRejected() throws {
        let frame = try InboundFrame.decode(text: receiptText(outcome: "somethingNewer"))

        #expect(frame == .receipt(MessageReceipt(messageId: Self.messageId, outcome: .rejected)))
    }

    @Test func receiptWithoutAMessageId_decode_throws() {
        #expect(throws: DecodingError.self) {
            try InboundFrame.decode(text: #"{"type":"receipt","outcome":"accepted"}"#)
        }
    }
}

/// Locates the test bundle (Swift Testing has no XCTestCase `Self.self` anchor).
private final class BundleToken {}
