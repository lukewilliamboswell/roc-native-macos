import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import HostWorkers
import Security

/// Whom a TLS connection trusts, with the certificates of tests/tool/tls_certificates.sh
/// and without a connection.
@MainActor
enum TcpTrustTests {
    static let cases: [Case] = [
        Case("TcpTrustTests.whoIsTrusted") {
            let root = try pem("root"), middle = try pem("middle"), chain = try pem("chain")
            let server = Array(chain.prefix(chain.count - middle.count))
            let cases: [(String, [UInt8], String, [UInt8]?, TcpDistrust?)] = [
                ("a good chain", chain, "localhost", root, nil),
                ("the Mac's authorities alone", chain, "localhost", nil, .unknownIssuer),
                ("a chain without its intermediate", server, "localhost", root, .unknownIssuer),
                ("an intermediate from the roots", server, "localhost", root + middle, nil),
                ("another name", chain, "example.com", root, .nameMismatch),
                ("an old certificate", try pem("expired") + middle, "localhost", root, .expired),
            ]
            for (name, sent, host, roots, distrust) in cases {
                let trust = try require(TcpTrust(host: host, pem: roots), "The roots for \(name) were not read.")
                let found = trust.check(try sentChain(sent))
                try check(found == distrust, "For \(name) the check said \(String(describing: found)).")
            }
        },
        Case("TcpTrustTests.roots") {
            let root = try pem("root"), one = try require(TcpRoots.read(root)?.first, "The root was not read.")
            let ends = Array("-----END CERTIFICATE-----\n".utf8), begins = Array("-----BEGIN CERTIFICATE-----\n".utf8)
            try check(TcpRoots.read(Array("A company\r\n".utf8) + root + root) == [one, one], "Text around certificates is a comment.")
            try check(TcpRoots.read((0..<TcpRoots.most).flatMap { _ in root })?.count == TcpRoots.most, "The most roots were not read.")
            let bad: [(String, [UInt8])] = [
                ("nothing", []), ("text", Array("hello".utf8)), ("too many", (0...TcpRoots.most).flatMap { _ in root }),
                ("too long", root + [UInt8](repeating: 10, count: TcpRoots.mostBytes)), ("a key", root + (try pem("server-key"))),
                ("half a certificate", Array(root.prefix(root.count / 2))), ("no base64", begins + Array("a*==\n".utf8) + ends),
                ("a cut group", begins + Array("abc\n".utf8) + ends), ("an empty block", begins + ends),
                ("no certificate", begins + Array("aGVsbG8=\n".utf8) + ends),
            ]
            for (name, text) in bad { try check(TcpTrust(host: "localhost", pem: text) == nil, "\(name) was read as roots.") }
        },
    ]

    private static func pem(_ name: String) throws -> [UInt8] {
        Array(try Data(contentsOf: URL(fileURLWithPath: "tests/apps/tcp/tests/fixtures/\(name).pem")))
    }

    /// What macOS hands to the check, with a policy that the check replaces.
    private static func sentChain(_ text: [UInt8]) throws -> SecTrust {
        let chain = try require(TcpRoots.read(text), "The chain was not read.").compactMap { SecCertificateCreateWithData(nil, Data($0) as CFData) }
        var trust: SecTrust?
        SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateBasicX509(), &trust)
        return try require(trust, "macOS made no trust object.")
    }
}
