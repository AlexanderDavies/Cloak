import Foundation
import Testing
@testable import Cloak

struct MessageLengthTests {
    /// Letters of one byte, characters that JSON escapes, and characters of four bytes.
    static let units = ["a", "\"\n", "\u{1F600}"]
    private static let sentAt = Date(timeIntervalSince1970: 1_798_510_044.123)

    /// A text of `unit`s whose content, once serialized, has exactly `size` bytes.
    static func text(of unit: String, size: Int) throws -> String {
        let empty = try MessageContent(sentAt: sentAt, text: "").serialized().count
        let one = try MessageContent(sentAt: sentAt, text: unit).serialized().count - empty
        let (count, rest) = (size - empty).quotientAndRemainder(dividingBy: one)
        return String(repeating: unit, count: count) + String(repeating: "a", count: rest)
    }

    @Test(arguments: units)
    func limit_isInBytesOfThePayload(unit: String) throws {
        let longest = MessageContent(sentAt: Self.sentAt, text: try Self.text(of: unit, size: 40_000))
        #expect(try longest.serialized().count == 40_000)
        #expect(!longest.isTooLong)
        #expect(MessageContent(sentAt: Self.sentAt, text: longest.text + "a").isTooLong)
    }

    /// Send is judged while the text is written, and the message is encrypted with the time it was saved.
    @Test(arguments: [0, 0.1, 0.000_123_4, 0.999_999])
    func length_doesNotDependOnTheFractionOfTheTime(fraction: Double) throws {
        let longest = try Self.text(of: "a", size: MessageContent.maximumSize)
        let content = MessageContent(sentAt: Date(timeIntervalSince1970: 1_798_510_044 + fraction), text: longest)

        #expect(try content.serialized().count == MessageContent.maximumSize)
    }

    /// The first message carries the key agreement too, and the contact's `sub` is as long as the server allows.
    @Test("spec:messaging/longest-first-message-fits", arguments: units)
    func longestFirstMessage_fitsOneFrame(unit: String) throws {
        let contact = String(repeating: "b", count: 255)
        let alice = try Install("alice")
        try alice.establisher.establishOutbound(with: try Install(contact).bundle(), recipientSub: contact)
        let content = MessageContent(sentAt: Self.sentAt, text: try Self.text(of: unit, size: 40_000))
        let payload = try alice.crypto.encrypt(content.serialized(), to: contact, deviceId: 1)
        #expect(payload.type == .preKey)

        let frame = try MessageEnvelope(
            messageId: UUID().uuidString, toSub: contact, toDeviceId: 1, fromDeviceId: 1, messageType: payload.type,
            conversationId: ConversationKey.of(["alice", contact]),
            ciphertext: payload.ciphertext.base64EncodedString(),
            toIdentityKey: payload.recipientIdentityKey.base64EncodedString()).jsonText()

        #expect(frame.utf8.count <= 65_536)
    }

    /// Base64 is full of slashes, and escaping them would make a frame's length depend on chance.
    @Test func slashes_areNotEscaped() throws {
        let frame = try MessageEnvelope(
            messageId: "m1", toSub: "bob", toDeviceId: 1, fromDeviceId: 1, messageType: .normal, conversationId: "c",
            ciphertext: "////").jsonText()
        #expect(frame.contains(#""ciphertext":"////""#))
    }
}
