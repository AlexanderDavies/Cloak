import Foundation
import Testing
@testable import Cloak

extension WebTraces {
    private static let page = "https://id.example.com/realms/cloak"

    /// A cache and a cookie storage of their own, in memory.
    static func separate() throws -> WebTraces {
        WebTraces(
            cache: URLCache(memoryCapacity: 1_000_000, diskCapacity: 0),
            // An ephemeral configuration has a storage of its own.
            cookies: try #require(URLSessionConfiguration.ephemeral.httpCookieStorage))
    }

    /// Leaves one cached response and one cookie.
    func leaveSome() throws {
        let url = try #require(URL(string: Self.page))
        let response = URLResponse(url: url, mimeType: nil, expectedContentLength: 1, textEncodingName: nil)
        cache.storeCachedResponse(
            CachedURLResponse(response: response, data: Data("x".utf8)), for: URLRequest(url: url))
        cookies.setCookie(try #require(HTTPCookie(properties: [
            .name: "session", .value: "x", .domain: "id.example.com", .path: "/"])))
        try #require(left() == ["response", "cookie"])
    }

    /// What is left of ``leaveSome()``.
    func left() throws -> [String] {
        let request = URLRequest(url: try #require(URL(string: Self.page)))
        return (cache.cachedResponse(for: request) == nil ? [] : ["response"])
            + (cookies.cookies ?? []).map { _ in "cookie" }
    }
}
