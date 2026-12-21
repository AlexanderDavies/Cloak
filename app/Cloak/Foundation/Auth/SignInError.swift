@preconcurrency import AppAuth
import Foundation

/// Why a sign-in failed, as far as the user is told: the only error `AuthService.login` throws.
enum SignInError: Error, Equatable, Sendable {
    /// The user or the app dismissed the sign-in; not a failure to report.
    case cancelled
    /// The device has no usable network.
    case offline
    /// The sign-in service cannot be reached, is too slow, or reported itself down or busy.
    case unavailable
    /// Anything else.
    case failed
}

/// Maps AppAuth's and URLSession's errors to ``SignInError``, and labels them for the log.
enum SignInErrorMapper {
    static func signInError(for error: any Error) -> SignInError {
        let outer = error as NSError
        let inner = underlying(of: outer)

        if outer.domain == OIDGeneralErrorDomain,
           [OIDErrorCode.userCanceledAuthorizationFlow, .programCanceledAuthorizationFlow]
            .map(\.rawValue).contains(outer.code) {
            return .cancelled
        }
        if let cause = urlCause(outer) ?? inner.flatMap(urlCause) {
            return cause == .offline ? .offline : .unavailable
        }
        if isBusy(outer) || (inner.map(isBusy) ?? false) {
            return .unavailable
        }
        return .failed
    }

    /// Domains and codes only, never a description: AppAuth's text can quote a response body.
    static func diagnostic(for error: any Error) -> String {
        let outer = error as NSError
        let inner = underlying(of: outer).map { "\($0.domain)/\($0.code)" } ?? "-"
        return "domain=\(outer.domain) code=\(outer.code) underlying=\(inner)"
    }

    private static func underlying(of error: NSError) -> NSError? {
        error.userInfo[NSUnderlyingErrorKey] as? NSError
    }

    private static func urlCause(_ error: NSError) -> URLErrorCause? {
        guard error.domain == NSURLErrorDomain else { return nil }
        return URLErrorCause(URLError.Code(rawValue: error.code))
    }

    /// A 429 or 5xx reply, or the OAuth server saying it is down or busy.
    private static func isBusy(_ error: NSError) -> Bool {
        switch error.domain {
        case OIDHTTPErrorDomain:
            return error.code == 429 || (500...599).contains(error.code)
        case OIDOAuthAuthorizationErrorDomain, OIDOAuthTokenErrorDomain:
            return error.code == OIDErrorCodeOAuth.serverError.rawValue
                || error.code == OIDErrorCodeOAuth.temporarilyUnavailable.rawValue
        default:
            return false
        }
    }
}
