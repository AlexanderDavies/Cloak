import Foundation
import Testing
@testable import Cloak

struct MessageContentTests {
    @Test func roundTripsThroughSerialization() throws {
        let original = MessageContent(sentAt: Date(timeIntervalSince1970: 1_700_000.123), text: "hi 🔒")
        let restored = try MessageContent.deserialize(try original.serialized())
        #expect(restored.text == "hi 🔒")
        #expect(abs(restored.sentAt.timeIntervalSince1970 - original.sentAt.timeIntervalSince1970) < 0.001)
    }

    /// An older app writes the fraction of a millisecond too.
    @Test func timeWithAFraction_isStillRead() throws {
        let payload = Data(#"{"sentAt":1798510044123.456,"text":"hi"}"#.utf8)

        let content = try MessageContent.deserialize(payload)

        #expect(content.text == "hi")
        #expect(abs(content.sentAt.timeIntervalSince1970 - 1_798_510_044.123_456) < 0.000_001)
    }

    @Test func time_isWrittenInWholeMilliseconds() throws {
        let content = MessageContent(sentAt: Date(timeIntervalSince1970: 1_798_510_044.123_456), text: "hi")

        let payload = try #require(String(bytes: try content.serialized(), encoding: .utf8))

        // The keys have no fixed order.
        #expect([#"{"sentAt":1798510044123,"text":"hi"}"#, #"{"text":"hi","sentAt":1798510044123}"#].contains(payload))
    }
}
