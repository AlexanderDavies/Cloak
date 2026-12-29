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
        do { return try serialized().count > Self.maximumSize } catch { return false }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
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
