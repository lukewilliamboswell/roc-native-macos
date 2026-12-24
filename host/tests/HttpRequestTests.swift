import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum HttpRequestTests {
    private static func requestBytes(method: String, headers: [(String, String)], body: String, timeoutMS: UInt32 = .max) -> [UInt8] {
        var bytes: [UInt8] = []
        Wire.putStr(&bytes, method)
        Wire.putStr(&bytes, "https://example.test/")
        Wire.putU32(&bytes, UInt32(headers.count))
        for (name, value) in headers {
            Wire.putStr(&bytes, name)
            Wire.putStr(&bytes, value)
        }
        Wire.putStr(&bytes, body)
        Wire.putU32(&bytes, timeoutMS)
        bytes += [1, 2]
        Wire.putU64(&bytes, 1 << 40)
        return bytes
    }

    static let cases: [Case] = [
        Case("HttpRequestTests.emptyHeaders") {
            var reader = Reader(requestBytes(method: "GET", headers: [], body: ""))
            let request = HttpRequest(&reader, progressMS: 20)
            let url = try require(request.urlRequest(), "A valid HTTPS request did not decode.")
            try check(reader.done && request.headers.isEmpty && request.body.isEmpty, "Expected an empty header list and body.")
            try check(url.httpMethod == "GET" && url.httpBody == nil, "Decoded the wrong request method or body.")
        },
        Case("HttpRequestTests.headerAndBody") {
            var reader = Reader(requestBytes(method: "POST", headers: [("Content-Type", "text/plain")], body: "Roc 🐦"))
            let request = HttpRequest(&reader, progressMS: 20)
            let url = try require(request.urlRequest(), "A valid HTTPS request did not decode.")
            try check(reader.done && request.timeoutMs == .max && request.maxBytes == 1 << 40 && request.progressMs == 20, "The timeout, the longest body or the progress did not decode.")
            try check(url.httpMethod == "POST" && url.httpBody == Data("Roc 🐦".utf8), "The POST body did not decode.")
            try check(url.value(forHTTPHeaderField: "Content-Type") == "text/plain" && url.httpShouldHandleCookies,
                      "The header or credentials policy did not decode.")
        },
        Case("HttpRequestTests.theTimeoutIsTheApps") {
            // Until then nothing need move. The host's timer keeps a shorter one.
            for (ms, idle) in [(0, 600), (2000, 600), (1_800_000, 1800), (.max, 4_294_967.295)] as [(UInt32, TimeInterval)] {
                var reader = Reader(requestBytes(method: "GET", headers: [], body: "", timeoutMS: ms))
                let request = HttpRequest(&reader, progressMS: 0)
                let url = try require(request.urlRequest(), "A valid HTTPS request did not decode.")
                try check(request.timeoutMs == ms && url.timeoutInterval == idle, "\(ms) ms became \(request.timeoutMs) ms, and \(url.timeoutInterval) s without movement.")
            }
        },
        Case("HttpRequestTests.truncatedRequest", fatalMessage: "command stream truncated") {
            var reader = Reader(Array(requestBytes(method: "GET", headers: [], body: "").dropLast()))
            _ = HttpRequest(&reader, progressMS: 20)
        },
        Case("HttpRequestTests.headersThatCantBeSent") {
            @MainActor func refused(_ headers: (String, String)...) -> String? {
                var reader = Reader(requestBytes(method: "GET", headers: headers, body: ""))
                return HttpRequest(&reader, progressMS: 20).refusedHeader
            }
            try check(refused(("Accept", "text/plain"), ("X-A_b!#", "tab\tand é"), ("Cookie", ""), ("Range", "bytes=0-3"), ("Via", "1.0 x")) == nil, "A header that can be sent was refused.")
            for name in ["", "X Y", "X:", "X\r\nY", "Xé"] { try check(refused(("Accept", "*/*"), (name, "a")) == name, "\(name) passed as a name.") }
            for value in ["a\r\nY: b", "a\n", "\ra", "a\0b"] { try check(refused(("X", value)) == "X", "\(value.debugDescription) passed as a value.") }
            for name in ["Host", "content-length", "Transfer-Encoding", "CONNECTION", "Keep-Alive", "Upgrade", "TE", "Trailer", "Expect", "Proxy-Connection", "HTTP2-Settings"] {
                try check(refused((name, "a")) == name, "The app may set \(name), which is the transport's.")
            }
        },
        Case("HttpRequestTests.failuresOfTheTransport") {
            let named: [(URLError.Code, HttpFailure)] = [
                (.timedOut, .timeout), (.unsupportedURL, .invalidUrl), (.notConnectedToInternet, .offline), (.cannotFindHost, .nameNotFound),
                (.dnsLookupFailed, .nameNotFound), (.cannotConnectToHost, .unreachable), (.networkConnectionLost, .connectionLost),
                (.serverCertificateUntrusted, .unknownIssuer), (.serverCertificateHasUnknownRoot, .unknownIssuer),
                (.serverCertificateHasBadDate, .expired), (.serverCertificateNotYetValid, .expired), (.secureConnectionFailed, .handshakeFailed),
                (.httpTooManyRedirects, .tooManyRedirects),
                (.appTransportSecurityRequiresSecureConnection, .unavailable(domain: NSURLErrorDomain, code: -1022)),
            ]
            for (code, failure) in named { try check(HttpFailure(URLError(code)) == failure, "\(code) became \(HttpFailure(URLError(code))).") }
            try check(HttpFailure(NSError(domain: "Other", code: -1001)) == .unavailable(domain: "Other", code: -1001), "A code of another domain got a name.")
            try check(HttpFailure(errno: ENOSPC) == .diskFull && HttpFailure(errno: EMFILE) == .tooManyHandles, "The disk's failures got other names.")
        },
        Case("HttpRequestTests.failurePayload") {
            try check(HttpFailure.timeout.payload == [7] && HttpFailure.notGranted.payload == [253] && HttpFailure.tooManyHandles.payload == [2, 13],
                      "A failure without operands has some.")
            try check(HttpFailure.refusedHeader(name: "Té").payload == [2, 2, 3, 0, 0, 0] + Array("Té".utf8), "The header lost its name.")
            try check(HttpFailure.unavailable(domain: "D", code: -2).payload == [2, 14, 254, 255, 255, 255, 255, 255, 255, 255, 1, 0, 0, 0, 68],
                      "The system's error lost its code or domain.")
        },
    ]
}
