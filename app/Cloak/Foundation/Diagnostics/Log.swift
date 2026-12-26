import Foundation
import GRDB
import OSLog

/// The app's `os.Logger`s (keel-ios:observability §15.1). Messages are fixed text plus ids, codes and the
/// server `traceId`; never a body, token, `sub`, handle or an error's description, which can carry any of them.
enum Log {
    /// The app's bundle id, so Console filters on it (keel-ios:observability).
    static let subsystem = "com.cloak.app"

    static func logger(category: String) -> Logger {
        Logger(subsystem: subsystem, category: category)
    }

    /// A safe label for a failure: the server's status, codes and `traceId`, an SQLite result code, a URL
    /// error code, a Keychain status, a decoding, lookup, sign-in or renewal error's case, a Cocoa error code (a file
    /// error's), or else only the error's type name. Never `localizedDescription`: a GRDB error's text carries its SQL,
    /// a decoding error's text the path into the payload and a file error's text the file's name.
    static func kind(of error: Error) -> String {
        switch error {
        case let error as HTTPStatusError:
            let codes = error.codes.isEmpty ? "-" : error.codes.joined(separator: ",")
            return "http status=\(error.status) codes=\(codes) traceId=\(error.traceId ?? "-")"
        case let error as DatabaseError:
            return "sqlite code=\(error.extendedResultCode.rawValue)"
        case let error as URLError:
            return "url code=\(error.code.rawValue)"
        case let error as DecodingError:
            return "decoding case=\(decodingCase(error))"
        case let error as UserLookupError:
            return "lookup case=\(lookupCase(error))"
        case let error as SignInError:
            return "signIn case=\(error)"
        case let error as RenewalError:
            return "renewal case=\(error)"
        case let error as KeychainSecret.KeychainError:
            return "keychain \(keychainCase(error))"
        case let error as CocoaError:
            return "cocoa code=\(error.code.rawValue)"
        default:
            return "type=\(String(describing: type(of: error)))"
        }
    }

    /// The case name, with the server's code and `traceId` for `rejected`; the cases carry no handle or `sub`.
    private static func lookupCase(_ error: UserLookupError) -> String {
        switch error {
        case .notFound: "notFound"
        case .offline: "offline"
        case .unauthorized: "unauthorized"
        case .unavailable: "unavailable"
        case let .rejected(code, traceId): "rejected code=\(code ?? "-") traceId=\(traceId ?? "-")"
        }
    }

    private static func keychainCase(_ error: KeychainSecret.KeychainError) -> String {
        switch error {
        case .random: "case=random"
        case let .status(status): "status=\(status)"
        case .undecodable: "case=undecodable"
        }
    }

    /// The case name only: a decoding error's context can quote the payload's values.
    private static func decodingCase(_ error: DecodingError) -> String {
        switch error {
        case .typeMismatch: "typeMismatch"
        case .valueNotFound: "valueNotFound"
        case .keyNotFound: "keyNotFound"
        case .dataCorrupted: "dataCorrupted"
        @unknown default: "unknown"
        }
    }
}

extension Logger {
    /// Logs a failed request by a fixed operation name (never its URL, which can hold a `sub` or a handle)
    /// with ``Log/kind(of:)``.
    func requestFailed(_ operation: StaticString, _ error: Error) {
        let kind = Log.kind(of: error)
        self.error("\(String(describing: operation), privacy: .public) failed \(kind, privacy: .public)")
    }
}
