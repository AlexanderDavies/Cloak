import Foundation

/// The server's `{data, errors, traceId}` envelope (keel-ios:api-and-errors §7.2), decoded here once for
/// every client. Tolerant: unknown fields are ignored, and `errors` and `traceId` may be absent or null.
struct WrappedResponse<T: Decodable>: Decodable {
    let data: T?
    let errors: [APIErrorItem]?
    let traceId: String?

    /// The `data` of a successful reply. A reply without `data` throws ``HTTPStatusError`` carrying the
    /// reply's codes and `traceId`, so the failure can still be matched to one server trace.
    static func data(from body: Data, status: Int = 200) throws -> T {
        let envelope = try JSONDecoder().decode(Self.self, from: body)
        guard let data = envelope.data else {
            throw HTTPStatusError(
                status: status, codes: envelope.errors?.map(\.code) ?? [], traceId: envelope.traceId)
        }
        return data
    }
}

/// One entry of the envelope's `errors`. The server's `message` is not kept: it is neither shown nor logged.
struct APIErrorItem: Decodable, Equatable, Sendable {
    let code: String
    let field: String?
}

/// A non-2xx reply, or a 2xx reply with no `data`, with the envelope's error codes and `traceId`
/// (keel-ios:observability §15.4: log the server `traceId` with every failed request).
struct HTTPStatusError: Error, Equatable, Sendable {
    let status: Int
    let codes: [String]
    let traceId: String?

    init(status: Int, codes: [String] = [], traceId: String? = nil) {
        self.status = status
        self.codes = codes
        self.traceId = traceId
    }

    /// Reads the codes and `traceId` from an error reply's body. A body that is not an envelope (a proxy's
    /// HTML page, say) leaves them empty: the status alone is the failure, so nothing is lost.
    init(status: Int, body: Data) {
        let envelope: WrappedResponse<IgnoredData>?
        do {
            envelope = try JSONDecoder().decode(WrappedResponse<IgnoredData>.self, from: body)
        } catch {
            envelope = nil
        }
        self.init(
            status: status, codes: envelope?.errors?.map(\.code) ?? [], traceId: envelope?.traceId)
    }

    /// Stands in for an error reply's `data`, which is read past, never used.
    private struct IgnoredData: Decodable {}
}
