import Foundation

/// Why a request has no response. The names are those of `Engine.HttpFailure`, and
/// `(fail-http …)` in a spec uses them too.
package enum HttpFailure: Error, Equatable, Sendable {
    case timeout, notGranted, invalidUrl, refusedHeader(name: String), offline, nameNotFound, unreachable, connectionLost
    case unknownIssuer, expired, handshakeFailed
    case tooManyRedirects, tooLarge, diskFull, tooManyHandles
    /// The file to send has gone or changed since the app got it.
    case fileUnreadable
    /// The system's own error, for a failure without a name here.
    case unavailable(domain: String, code: Int64)

    /// Those that a spec can name.
    package static let named: [String: HttpFailure] = [
        "timeout": .timeout, "offline": .offline, "name-not-found": .nameNotFound, "unreachable": .unreachable,
        "connection-lost": .connectionLost, "unknown-issuer": .unknownIssuer, "expired": .expired, "handshake-failed": .handshakeFailed,
        "too-many-redirects": .tooManyRedirects, "too-large": .tooLarge, "disk-full": .diskFull, "too-many-handles": .tooManyHandles,
        "file-unreadable": .fileUnreadable,
    ]

    /// What the transport says.
    package init(_ error: any Error) {
        let error = error as NSError
        self = error.domain == NSURLErrorDomain ? Self.byCode[error.code] ?? Self.unnamed(error) : Self.unnamed(error)
    }

    /// The disk refused the body of an answer, or the copy of a file to send.
    package init(errno code: Int32) {
        switch code {
        case ENOSPC, EDQUOT: self = .diskFull
        case EMFILE, ENFILE: self = .tooManyHandles
        default: self = .unavailable(domain: NSPOSIXErrorDomain, code: Int64(code))
        }
    }

    private static func unnamed(_ error: NSError) -> HttpFailure { .unavailable(domain: error.domain, code: Int64(error.code)) }

    private static let byCode: [Int: HttpFailure] = [
        NSURLErrorTimedOut: .timeout, NSURLErrorBadURL: .invalidUrl, NSURLErrorUnsupportedURL: .invalidUrl,
        NSURLErrorNotConnectedToInternet: .offline, NSURLErrorCannotFindHost: .nameNotFound, NSURLErrorDNSLookupFailed: .nameNotFound,
        NSURLErrorCannotConnectToHost: .unreachable, NSURLErrorNetworkConnectionLost: .connectionLost,
        NSURLErrorServerCertificateUntrusted: .unknownIssuer, NSURLErrorServerCertificateHasUnknownRoot: .unknownIssuer,
        NSURLErrorServerCertificateHasBadDate: .expired, NSURLErrorServerCertificateNotYetValid: .expired,
        NSURLErrorSecureConnectionFailed: .handshakeFailed, NSURLErrorHTTPTooManyRedirects: .tooManyRedirects,
    ]

    package var outcome: ObserveOutcome {
        if case .timeout = self { .timeout } else { .failed }
    }

    /// The answer's tag and body: tag 2 has the kind of failure and what it says, and
    /// two failures have a tag of their own (docs/wire-numbers.adoc).
    package var payload: [UInt8] {
        switch self {
        case .timeout: return [7]
        case .notGranted: return [253]
        case .invalidUrl: return [2, 1]
        case .refusedHeader(let name):
            var bytes: [UInt8] = [2, 2]
            Wire.putStr(&bytes, name)
            return bytes
        case .offline: return [2, 3]
        case .nameNotFound: return [2, 4]
        case .unreachable: return [2, 5]
        case .connectionLost: return [2, 6]
        case .unknownIssuer: return [2, 7]
        case .expired: return [2, 8]
        case .handshakeFailed: return [2, 9]
        case .tooManyRedirects: return [2, 10]
        case .tooLarge: return [2, 11]
        case .diskFull: return [2, 12]
        case .tooManyHandles: return [2, 13]
        case .unavailable(let domain, let code):
            var bytes: [UInt8] = [2, 14]
            Wire.putI64(&bytes, code)
            Wire.putStr(&bytes, domain)
            return bytes
        case .fileUnreadable: return [2, 15]
        }
    }
}
