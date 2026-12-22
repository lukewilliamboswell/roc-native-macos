import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum HttpRequestTests {
    private static func requestBytes(method: String, headers: [(String, String)], body: String) -> [UInt8] {
        var bytes: [UInt8] = []
        Wire.putStr(&bytes, method)
        Wire.putStr(&bytes, "https://example.test/")
        Wire.putU32(&bytes, UInt32(headers.count))
        for (name, value) in headers {
            Wire.putStr(&bytes, name)
            Wire.putStr(&bytes, value)
        }
        Wire.putStr(&bytes, body)
        Wire.putU32(&bytes, UInt32.max)
        bytes += [1, 2]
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
            try check(reader.done && request.timeoutMs == 600_000 && request.progressMs == 20, "The timeout or progress did not decode.")
            try check(url.httpMethod == "POST" && url.httpBody == Data("Roc 🐦".utf8), "The POST body did not decode.")
            try check(url.value(forHTTPHeaderField: "Content-Type") == "text/plain" && url.httpShouldHandleCookies,
                      "The header or credentials policy did not decode.")
        },
        Case("HttpRequestTests.truncatedRequest", fatalMessage: "command stream truncated") {
            var reader = Reader(Array(requestBytes(method: "GET", headers: [], body: "").dropLast()))
            _ = HttpRequest(&reader, progressMS: 20)
        },
        Case("HttpRequestTests.failurePayload") {
            try check(HttpFailure("Offline 🐦").payload == [2] + Array("Offline 🐦".utf8), "Wrote an incorrect failure payload.")
        },
    ]
}
