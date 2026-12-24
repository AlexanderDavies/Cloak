import Testing
@testable import Cloak

@Suite struct WebSocketEncodingTests {
    @Test func encodesEnvelopeToJSONText() throws {
        let env = MessageEnvelope(
            messageId: "m1", toSub: "bob-sub",
            toDeviceId: 1, fromDeviceId: 2,
            messageType: .normal, conversationId: "convo-1", ciphertext: "AQID")
        let text = try env.jsonText()
        #expect(text.contains("\"toSub\":\"bob-sub\""))
        #expect(text.contains("\"ciphertext\":\"AQID\""))
    }

    @Test("spec:messaging/envelope-round-trips-through-a-frame")
    func decodeRoundTripsEncodedEnvelope() throws {
        let env = MessageEnvelope(
            messageId: "m1", toSub: "bob-sub",
            toDeviceId: 1, fromDeviceId: 2,
            messageType: .preKey, conversationId: "convo-1", ciphertext: "AQID")
        #expect(try InboundFrame.decode(text: try env.jsonText()) == .message(env))
    }

    @Test("spec:messaging/non-envelope-text-is-ignored")
    func unknownText_decode_throws() {
        #expect(throws: DecodingError.self) { try InboundFrame.decode(text: "not json") }
        #expect(throws: DecodingError.self) { try InboundFrame.decode(text: #"{"toSub":"bob"}"#) }  // missing fields
        #expect(throws: DecodingError.self) { try InboundFrame.decode(text: #"{"type":"somethingNewer"}"#) }
    }
}
