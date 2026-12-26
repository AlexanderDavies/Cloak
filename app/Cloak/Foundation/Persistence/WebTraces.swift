import Foundation

/// What web requests leave on this iPhone.
struct WebTraces: Sendable {
    let cache: URLCache
    let cookies: HTTPCookieStorage

    func empty() {
        cache.removeAllCachedResponses()
        cookies.cookies?.forEach(cookies.deleteCookie)
    }
}
