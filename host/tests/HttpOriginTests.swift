import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum HttpOriginTests {
    typealias Origin = (secure: Bool, host: String, port: UInt16)

    /// Construct an ABI response independently of the host decoder.
    nonisolated static func response(_ features: Set<Feature>, origins: [Origin] = [], endpoints: [(UInt8, String, UInt16)] = [], programs: [String] = [], schemes: [String] = []) -> [UInt8] {
        var bytes: [UInt8] = [0]
        Wire.putU32(&bytes, UInt32(features.count))
        for (index, feature) in Feature.allCases.enumerated() where features.contains(feature) {
            var body: [UInt8] = []
            if feature == .http {
                Wire.putU32(&body, UInt32(origins.count))
                for (secure, host, port) in origins {
                    body.append(secure ? 1 : 0)
                    Wire.putStr(&body, host)
                    Wire.putU16(&body, port)
                }
            }
            if feature == .tcp {
                Wire.putU32(&body, UInt32(endpoints.count))
                for (form, host, port) in endpoints {
                    body.append(form)
                    Wire.putStr(&body, host)
                    Wire.putU16(&body, port)
                }
            }
            if feature == .cmd {
                Wire.putU32(&body, UInt32(programs.count))
                for path in programs { Wire.putStr(&body, path) }
            }
            if feature == .openURLs {
                Wire.putU32(&body, UInt32(schemes.count))
                for scheme in schemes { Wire.putStr(&body, scheme) }
            }
            bytes.append(UInt8(index + 1))
            Wire.putU32(&bytes, UInt32(body.count))
            bytes.append(contentsOf: body)
        }
        return bytes
    }

    private static func url(_ text: String) throws -> URL {
        try require(URL(string: text), "Foundation refused \(text)")
    }

    private static func rejects(_ bytes: [UInt8], message: String = "the engine returned a malformed grant table") throws {
        do {
            _ = try GrantTable.decode(bytes)
            try check(false, "Decoded invalid grant response \(bytes)")
        } catch let problem as GrantProblem {
            try check(problem.description == message, "Wrong grant problem: \(problem)")
        }
    }

    static let cases: [Case] = [
        Case("HttpOriginTests.canonicalWireTable") {
            let bytes: [UInt8] = [
                0, 12, 0, 0, 0,
                1, 38, 0, 0, 0, 2, 0, 0, 0,
                0, 9, 0, 0, 0, 49, 50, 55, 46, 48, 46, 48, 46, 49, 9, 0,
                1, 11, 0, 0, 0, 101, 120, 97, 109, 112, 108, 101, 46, 99, 111, 109, 187, 1,
                2, 0, 0, 0, 0,
                3, 0, 0, 0, 0,
                4, 0, 0, 0, 0,
                5, 34, 0, 0, 0, 3, 0, 0, 0,
                0, 9, 0, 0, 0, 49, 50, 55, 46, 48, 46, 48, 46, 49, 9, 0,
                1, 0, 0, 0, 0, 124, 2,
                2, 0, 0, 0, 0, 0, 0,
                6, 17, 0, 0, 0, 1, 0, 0, 0,
                9, 0, 0, 0, 47, 98, 105, 110, 47, 101, 99, 104, 111,
                7, 0, 0, 0, 0,
                8, 0, 0, 0, 0,
                9, 0, 0, 0, 0,
                10, 13, 0, 0, 0, 1, 0, 0, 0,
                5, 0, 0, 0, 104, 116, 116, 112, 115,
                11, 0, 0, 0, 0,
                12, 0, 0, 0, 0,
            ]
            let table = try GrantTable.decode(bytes)
            try check(Feature.allCases.allSatisfy(table.contains), "Lost a feature while decoding.")
            try check(try table.admits(url: url("http://127.0.0.1:9/")), "Lost the HTTP origin.")
            try check(try table.admits(url: url("HTTPS://EXAMPLE.com.:443/a?b#c")), "Lost the HTTPS origin.")
            try check(table.admits(program: "/bin/echo") && !table.admits(program: "/bin/ls"), "Lost the program, or let another one in.")
            try rejects(response([.cmd], programs: ["bin/echo"]))
            try check(table.admits(scheme: "https") && table.admits(scheme: "HTTPS") && !table.admits(scheme: "http"), "Lost the scheme, or let another one in.")
            for scheme in ["file", "HTTPS", ""] { try rejects(response([.openURLs], schemes: [scheme])) }
            let workers = try GrantTable.decode([0, 1, 0, 0, 0, 2, 0, 0, 0, 0])
            let audio = try GrantTable.decode([0, 1, 0, 0, 0, 3, 0, 0, 0, 0])
            try check(workers.contains(.workers) && !workers.contains(.audio), "Wire ID 2 did not grant only workers.")
            try check(audio.contains(.audio) && !audio.contains(.workers), "Wire ID 3 did not grant only audio.")
            let emptyHttp = try GrantTable.decode(response([.http]))
            try check(emptyHttp.contains(.http), "Empty HTTP grant was treated as absent.")
            try check(try !emptyHttp.admits(url: url("https://example.com")), "Empty HTTP grant admitted an origin.")
            let full = try GrantTable.decode(response([.http], origins: (1...64).map { (true, "example.com", UInt16($0)) }))
            try check(try full.admits(url: url("https://example.com:64")), "The 64th origin was lost.")
            try check(try !full.admits(url: url("https://example.com:65")), "An origin outside the capped list was admitted.")
        },
        Case("HttpOriginTests.malformedWireTables") {
            let canonical = response([.http, .workers, .audio], origins: [(true, "example.com", 443)])
            for length in 0..<canonical.count {
                try rejects(Array(canonical.prefix(length)))
            }
            try rejects(canonical + [0])
            try rejects([2])
            try rejects([1])
            try rejects([1, 255])
            try rejects([1, 97, 10])
            try rejects([1] + Array("grants entry 1 is invalid".utf8), message: "grants entry 1 is invalid")
            try rejects([0, 1, 0, 0, 0, UInt8(Feature.allCases.count + 1), 0, 0, 0, 0])
            try rejects([0, 1, 0, 0, 0, 2, 1, 0, 0, 0, 0])
            try rejects([0, 2, 0, 0, 0, 3, 0, 0, 0, 0, 2, 0, 0, 0, 0])
            try rejects([0, 2, 0, 0, 0, 2, 0, 0, 0, 0, 2, 0, 0, 0, 0])
            try rejects([0, 1, 0, 0, 0, 1, 4, 0, 0, 0, 65, 0, 0, 0])
            try rejects([0, 1, 0, 0, 0, 1, 12, 0, 0, 0, 1, 0, 0, 0, 2, 1, 0, 0, 0, 97, 80, 0])
            try rejects([0, 1, 0, 0, 0, 1, 12, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 255, 80, 0])
            for host in ["EXAMPLE.com", "example.com.", "127.0.0.1.", "0177.0.0.1", "127.1", "x.0xABC", "例.example"] {
                try rejects(response([.http], origins: [(false, host, 80)]))
            }
            try rejects(response([.http], origins: [(false, "example.com", 0)]))
            try rejects(response([.http], origins: [(false, "example.com", 80), (false, "example.com", 80)]))
            try rejects(response([.http], origins: [(true, "example.com", 443), (false, "example.com", 80)]))
            try rejects(response([.http], origins: [(false, "z.example", 80), (false, "a.example", 80)]))
            try rejects(response([.http], origins: [(false, "example.com", 81), (false, "example.com", 80)]))
        },
        Case("HttpOriginTests.admitsOnlyCanonicalOrigins") {
            let longHost = Array(repeating: String(repeating: "a", count: 63), count: 3)
                .joined(separator: ".") + "." + String(repeating: "b", count: 61)
            let origins: [Origin] = [
                (false, "127.0.0.1", 80),
                (false, "example.com", 80),
                (true, longHost, 443),
                (true, "example.com", 443),
                (true, "example.com", 65535),
                (true, "xn--bcher-kva.example", 443),
            ]
            let table = try GrantTable.decode(response([.http], origins: origins))
            for accepted in [
                "http://EXAMPLE.com./any/path?query#fragment", "http://example.com:80/", "http://127.0.0.1/",
                "HTTPS://EXAMPLE.COM", "https://example.com.:65535/", "https://xn--bcher-kva.example",
                "https://\(longHost.uppercased())./",
            ] {
                try check(try table.admits(url: url(accepted), source: accepted), "Refused \(accepted)")
            }
            for refused in [
                "http://example.com:443/", "https://example.com:80/", "https://sub.example.com/", "https://example.org/",
                "https://example.com..", "https://.example.com/", "https://-example.com/", "https://name-.com/",
                "http://127.0.0.1./", "http://0177.0.0.1", "http://127.1", "http://0x7f000001",
                "http://2130706433", "http://127.0.0.256", "http://example.0x", "http://example.0xa",
                "https://user:pass@example.com/", "https://@example.com/", "https://example.com@evil.test/",
                "https://[::1]/", "https://example.com:0/", "https://example.com:65536/", "https://example.com:0443/",
                "https://example.com:/", "https://ex%61mple.com/", "https://example.com%00/", "https://exa mple.com/",
                "https://bücher.example/", "http:example.com", "ftp://example.com", "//example.com/",
            ] {
                if let parsed = URL(string: refused) {
                    try check(!table.admits(url: parsed, source: refused), "Admitted \(refused)")
                }
            }
            let punycode = try url("https://xn--bcher-kva.example")
            try check(!table.admits(url: punycode, source: "https://bücher.example"), "Accepted an IDNA-normalized source.")
            let granted = try url("https://example.com")
            try check(!table.admits(url: granted, source: "https://example.org"), "Authorized a URL with a different source origin.")
        },
        Case("HttpOriginTests.threeRedirectOutcomes") {
            let table = try GrantTable.decode(response([.http], origins: [
                (false, "example.com", 80),
                (true, "example.com", 443),
                (true, "example.org", 443),
            ]))
            let initial = try url("https://example.com/start")
            let cases: [(String, GrantTable.RedirectDecision)] = [
                ("https://EXAMPLE.COM.:443/next", .follow),
                ("http://example.com/", .returnResponse),
                ("https://example.org/", .returnResponse),
                ("https://example.com:444/", .deny),
                ("https://example.net/", .deny),
                ("https://user@example.com/", .deny),
                ("https://ex%61mple.com/", .deny),
                ("https://example.com:0443/", .deny),
                ("ftp://example.com/", .deny),
            ]
            for (target, expected) in cases {
                try check(try table.redirect(from: initial, to: url(target)) == expected, "Wrong redirect decision for \(target)")
            }
            try check(table.redirect(from: initial, to: nil) == .deny, "Followed a redirect without a URL.")
        },
    ]
}
