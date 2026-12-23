import CoreFoundation
import Dispatch
import HostCore
import Network
import Security
import Synchronization

/// The TLS of one connection: whom it trusts, and why it did not trust the server.
/// macOS's own check says the same for another name and an unknown issuer, and can
/// fetch a certificate from a host that no grant lists.
final class TcpTrust: @unchecked Sendable {
    /// One check at a time, so that many handshakes need one thread.
    private static let queue = DispatchQueue(label: "roc-native-macos.tcp.trust", qos: .userInitiated)

    private let host: String
    private let roots: [SecCertificate]
    private let found = Mutex<TcpDistrust?>(nil)

    /// Nil when `pem` has no certificates, or something else. Empty for the Mac's authorities alone.
    init?(host: String, pem: [UInt8]?) {
        self.host = host
        guard let pem else {
            roots = []
            return
        }
        guard let read = TcpRoots.read(pem) else { return nil }
        roots = read.compactMap { bytes in CFDataCreate(nil, bytes, bytes.count).flatMap { SecCertificateCreateWithData(nil, $0) } }
        if roots.count != read.count { return nil }
    }

    /// Why the server was refused, once macOS says that the handshake failed.
    var distrust: TcpDistrust? { found.withLock { $0 } }

    /// The part of a connection's stack above TCP.
    func options() -> nw_protocol_options_t {
        let tls = nw_tls_create_options(), security = nw_tls_copy_sec_protocol_options(tls)
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        // A resumed session may bring no certificate to check, and another connection can
        // have opened it with other roots.
        sec_protocol_options_set_tls_resumption_enabled(security, false)
        sec_protocol_options_set_verify_block(security, { [self] _, trust, answer in
            let distrust = check(sec_trust_copy_ref(trust).takeRetainedValue())
            found.withLock { $0 = distrust }
            answer(distrust == nil)
        }, Self.queue)
        return tls
    }

    /// Nil when the server is the one that the app asked for.
    func check(_ trust: SecTrust) -> TcpDistrust? {
        // Without one of these the check would be another one, for example for any name.
        var status = SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
        if status == errSecSuccess { status = SecTrustSetNetworkFetchAllowed(trust, false) }
        if status == errSecSuccess, !roots.isEmpty {
            status = SecTrustSetAnchorCertificates(trust, roots as CFArray)
            // The Mac's authorities stay.
            if status == errSecSuccess { status = SecTrustSetAnchorCertificatesOnly(trust, false) }
        }
        guard status == errSecSuccess else { return .handshakeFailed(status) }
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) { return nil }
        let code = error.map { Int32(truncatingIfNeeded: CFErrorGetCode($0)) } ?? errSecNotTrusted
        switch code {
        case errSecCertificateExpired, errSecCertificateNotValidYet: return .expired
        case errSecHostNameMismatch: return .nameMismatch
        case errSecCreateChainFailed, errSecNotTrusted: return .unknownIssuer
        default: return .handshakeFailed(code)
        }
    }
}
