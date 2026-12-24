import Foundation

/// Real `HTTPRunner` over `URLSession` (platform edge; excluded from coverage).
/// Throws `HTTPStatusError`, with the envelope's codes and `traceId`, on any non-2xx HTTP response.
struct URLSessionHTTPRunner: HTTPRunner {
    func send(_ request: URLRequest) async throws {
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HTTPStatusError(status: http.statusCode, body: data)
        }
    }
}

/// Real `HTTPGetRunner` over `URLSession` (platform edge; excluded from coverage).
/// Returns the response body as `Data`; throws `HTTPStatusError`, with the envelope's codes and
/// `traceId`, on any non-2xx response.
struct URLSessionHTTPGetRunner: HTTPGetRunner {
    func get(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HTTPStatusError(status: http.statusCode, body: data)
        }
        return data
    }
}

/// Real `HTTPFormRunner` over `URLSession` (platform edge; excluded from coverage).
/// Returns every HTTP reply with its status; throws `URLError` when there is none.
struct URLSessionHTTPFormRunner: HTTPFormRunner {
    func post(_ request: URLRequest) async throws -> (body: Data, status: Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode)
    }
}
