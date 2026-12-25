import Testing
import Foundation
@testable import Cloak

@Suite struct MessageEnvelopeTests {
    /// The frame this device sends: exactly the contract's fields, so no `fromSub`.
    @Test func sentFrame_encodesToExactlyTheContractsFields() throws {
        let envelope = MessageEnvelope(
            messageId: "11111111-1111-1111-1111-111111111111", toSub: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
            toDeviceId: 1, fromDeviceId: 1, messageType: .preKey,
            conversationId: "32eaa687f333efc245cc57c857f22ca5fb0e4757ea0a3c147ee2b6da131f77d0",
            ciphertext: "BASE64_OPAQUE", toIdentityKey: "BQECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8g")

        #expect(try fields(of: Data(envelope.jsonText().utf8)) == fields(of: fixture("slice3-message-envelope")))
    }

    /// The frame this device receives: with the sender the server stamped, and no `toIdentityKey`.
    @Test func receivedFrame_decodesFromTheContractsFixture() throws {
        let envelope = try JSONDecoder().decode(MessageEnvelope.self, from: fixture("slice3-message-delivery"))

        #expect(envelope == MessageEnvelope(
            messageId: "11111111-1111-1111-1111-111111111111", toSub: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
            toDeviceId: 1, fromDeviceId: 1, messageType: .preKey,
            conversationId: "32eaa687f333efc245cc57c857f22ca5fb0e4757ea0a3c147ee2b6da131f77d0",
            ciphertext: "BASE64_OPAQUE", fromSub: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"))
    }

    @Test func outboundEnvelopeOmitsFromSubWhenNil() throws {
        // The inbound frame the client sends has no fromSub — it must not appear in the wire JSON,
        // so the server's inbound DTO (which has no such field) is unaffected.
        let env = MessageEnvelope(
            messageId: "m1", toSub: "bob", toDeviceId: 1, fromDeviceId: 1,
            messageType: .preKey, conversationId: "convo-1", ciphertext: "AQID")
        #expect(env.fromSub == nil)
        #expect(!(try env.jsonText()).contains("fromSub"))
    }

    @Test func outboundEnvelopeOmitsToIdentityKeyWhenNil() throws {
        let env = MessageEnvelope(
            messageId: "m1", toSub: "bob", toDeviceId: 1, fromDeviceId: 1,
            messageType: .preKey, conversationId: "convo-1", ciphertext: "AQID")
        #expect(!(try env.jsonText()).contains("toIdentityKey"))
    }

    @Test(arguments: ["slice3-message-envelope", "slice3-message-delivery"])
    func jsonTextRoundTrips(fixtureName: String) throws {
        let env = try JSONDecoder().decode(MessageEnvelope.self, from: fixture(fixtureName))
        let decoded = try MessageEnvelope.decode(text: try env.jsonText())
        #expect(decoded == env)
    }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: #require(Bundle(for: BundleToken.self).url(forResource: name, withExtension: "json")))
    }

    private func fields(of json: Data) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: json) as? NSDictionary)
    }
}

/// Locates the test bundle (Swift Testing has no XCTestCase `Self.self` anchor).
private final class BundleToken {}
