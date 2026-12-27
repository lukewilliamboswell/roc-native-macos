/// Why TLS did not start.
package enum TcpDistrust: Equatable, Sendable {
    case unknownIssuer, expired, nameMismatch, invalidRoots
    /// With macOS's number of what went wrong.
    case handshakeFailed(Int32)
}

/// The authorities that an app adds, as PEM text.
package enum TcpRoots {
    package static let most = 64
    package static let mostBytes = 1 << 20

    /// The certificates in their binary form. Text around them is a comment. Nil when
    /// there are none or too many, and for another kind of block, such as a private key.
    package static func read(_ pem: [UInt8]) -> [[UInt8]]? {
        guard pem.count <= mostBytes else { return nil }
        var found: [[UInt8]] = [], block: [UInt8]?
        for line in pem.split(whereSeparator: { $0 == 10 || $0 == 13 }) {
            if line.starts(with: "-----BEGIN ".utf8) {
                guard block == nil, line.starts(with: "-----BEGIN CERTIFICATE-----".utf8) else { return nil }
                block = []
            } else if line.starts(with: "-----END CERTIFICATE-----".utf8) {
                guard let text = block, let bytes = decode(text), found.count < most else { return nil }
                found.append(bytes)
                block = nil
            } else {
                block?.append(contentsOf: line)
            }
        }
        return block == nil && !found.isEmpty ? found : nil
    }

    /// Base64, with spaces between.
    private static func decode(_ text: [UInt8]) -> [UInt8]? {
        var bytes: [UInt8] = [], bits: UInt32 = 0, digits = 0, padding = 0
        for character in text {
            let digit: UInt8
            switch character {
            case 65...90: digit = character - 65
            case 97...122: digit = character - 71
            case 48...57: digit = character + 4
            case 43: digit = 62
            case 47: digit = 63
            case 61: digit = 0; padding += 1
            case 32, 9: continue
            default: return nil
            }
            guard character == 61 || padding == 0 else { return nil }
            bits = bits << 6 | UInt32(digit)
            digits += 1
            if digits % 4 == 0 {
                for shift in [16, 8, 0] as [UInt32] { bytes.append(UInt8(truncatingIfNeeded: bits >> shift)) }
            }
        }
        guard digits % 4 == 0, padding <= 2, bytes.count > padding else { return nil }
        bytes.removeLast(padding)
        return bytes
    }
}
