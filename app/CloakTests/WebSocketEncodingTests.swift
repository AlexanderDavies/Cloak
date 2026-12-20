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
        #expect(try MessageEnvelope.decode(text: try env.jsonText()) == env)
    }

    @Test("spec:messaging/non-envelope-text-is-ignored")
    func nonEnvelopeText_decode_throwsADecodingError() {
        #expect(throws: DecodingError.self) { try MessageEnvelope.decode(text: "not json") }
        #expect(throws: DecodingError.self) { try MessageEnvelope.decode(text: #"{"toSub":"bob"}"#) }  // missing fields
    }
}
