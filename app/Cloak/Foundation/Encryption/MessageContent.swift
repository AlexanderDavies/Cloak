import Foundation

/// The sender-authoritative message payload encrypted as the Signal plaintext (spec: "decrypt once"
/// stores this locally). `sentAt` drives display order — it never travels as cleartext metadata.
struct MessageContent: Codable, Equatable, Sendable {
    /// The most bytes a serialized content may have. Encrypted, with the largest key material and routing fields around
    /// it, it then fits in one frame of 65,536 bytes.
    static let maximumSize = 40_000

    let sentAt: Date
    let text: String

    /// One that cannot be serialized is not: encrypting it fails, and says why.
    var isTooLong: Bool {
        // Serialized it is longer still, so a huge one is not serialized on every keystroke.
        guard text.utf8.count <= Self.maximumSize else { return true }
        do { return try serialized().count > Self.maximumSize } catch { return false }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        // Whole milliseconds, so that the size does not depend on the moment: a text is measured while it is written,
        // and serialized later with the time it was saved.
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Int64((date.timeIntervalSince1970 * 1000).rounded()))
        }
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    func serialized() throws -> Data { try Self.encoder().encode(self) }

    static func deserialize(_ data: Data) throws -> MessageContent {
        try decoder().decode(MessageContent.self, from: data)
    }
}
