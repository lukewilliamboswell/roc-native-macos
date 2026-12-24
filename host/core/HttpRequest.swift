import Foundation

/// The engine already caps `timeout_ms` at 600 s; the host caps it again.
let maxHttpTimeoutMs: UInt32 = 600_000

package struct HttpRequest {
    package let method: String
    package let url: String
    let headers: [(String, String)]
    package let body: String
    package let timeoutMs: UInt32
    package let cache: UInt8
    package let credentials: UInt8
    package let maxBytes: UInt64
    package let progressMs: UInt32

    /// `method:str url:str n:u32 (name:str value:str)* body:str timeout_ms:u32
    /// cache:u8 credentials:u8 max_bytes:u64`
    package init(_ r: inout Reader, progressMS: UInt32) {
        method = r.str()
        url = r.str()
        headers = (0..<r.u32()).map { _ in (r.str(), r.str()) }
        body = r.str()
        timeoutMs = min(r.u32(), maxHttpTimeoutMs)
        cache = r.u8()
        credentials = r.u8()
        maxBytes = r.u64()
        progressMs = progressMS
        if !(1...5).contains(cache) { fatal("HTTP service: cache policy \(cache) is not 1-5") }
        if !(1...2).contains(credentials) { fatal("HTTP service: credentials policy \(credentials) is not 1-2") }
        if progressMs != 0 && progressMs < 16 { fatal("HTTP service: progress_ms \(progressMs) is neither 0 nor at least 16") }
    }

    /// Headers with which `URLSession` frames the request and keeps the connection. One
    /// from the app would change how a server reads the request, or would not be sent.
    private static let headersOfTheTransport: Set<String> = [
        "connection", "content-length", "expect", "host", "http2-settings", "keep-alive", "proxy-connection", "te", "trailer",
        "transfer-encoding", "upgrade",
    ]

    /// The name of the first header that can't be sent as it is: the name is no token
    /// (RFC 9110, 5.6.2), the value has a line break or a NUL, or the header is the transport's.
    package var refusedHeader: String? {
        headers.first { name, value in
            name.isEmpty || !name.utf8.allSatisfy(Self.isTokenByte) || value.utf8.contains { [0, 10, 13].contains($0) }
                || Self.headersOfTheTransport.contains(name.lowercased())
        }?.0
    }

    private static func isTokenByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"): true
        default: "!#$%&'*+-.^_`|~".utf8.contains(byte)
        }
    }

    /// The URLRequest, or nil when the URL is not an absolute http(s) URL.
    ///
    /// cache: Default → useProtocolCachePolicy; NoStore → reload ignoring the
    /// cache, and the response is not stored (see `willCacheResponse`);
    /// Reload → reload ignoring the cache (the response is stored); NoCache →
    /// reload ignoring the cache (URLSession has no conditional revalidation
    /// policy, so this is stricter than Fetch's); ForceCache →
    /// returnCacheDataElseLoad.
    ///
    /// credentials: a native app has no page origin, so every request is
    /// cross-origin: SameOrigin sends and stores no cookies
    /// (`httpShouldHandleCookies = false`); Include uses the shared cookie
    /// store.
    package func urlRequest() -> URLRequest? {
        guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https", u.host != nil else {
            return nil
        }
        var q = URLRequest(url: u.withoutLastDot)
        q.httpMethod = method
        for (name, value) in headers { q.addValue(value, forHTTPHeaderField: name) }
        if method != "GET" && method != "HEAD" && !body.isEmpty { q.httpBody = Data(body.utf8) }
        switch cache {
        case 1: q.cachePolicy = .useProtocolCachePolicy
        case 5: q.cachePolicy = .returnCacheDataElseLoad
        default: q.cachePolicy = .reloadIgnoringLocalCacheData
        }
        q.httpShouldHandleCookies = credentials == 2
        // URLSession's own idle timeout; the request's `timeout_ms` is the
        // host's timer, so it answers `Timeout` exactly when asked.
        q.timeoutInterval = Double(maxHttpTimeoutMs) / 1000
        return q
    }
}

extension URL {
    /// The URL with `example.com` for `example.com.`. Both name one host, and one grant
    /// allows both, but macOS finds the exception for plain HTTP only under the first.
    package var withoutLastDot: URL {
        var bytes = Array(((self as NSURL).absoluteString ?? "").utf8)
        guard let colon = bytes.firstIndex(of: 58), bytes[colon...].starts(with: [58, 47, 47]) else { return self }
        let end = bytes[(colon + 3)...].firstIndex { [47, 63, 35].contains($0) } ?? bytes.endIndex
        let host = bytes[..<end].lastIndex(of: 64).map { $0 + 1 } ?? colon + 3
        let last = (bytes[host..<end].firstIndex(of: 58) ?? end) - 1
        guard last > host, bytes[last] == 46 else { return self }
        bytes.remove(at: last)
        return URL(string: String(decoding: bytes, as: UTF8.self)) ?? self
    }
}
