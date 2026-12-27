import Foundation

/// What the program declared it reads at boot (`docs/wire-numbers.adoc`, "Boot and declaration sections"):
/// the platform attaches sections 2, 6, 10, 11 and 12 as `tag:u8 len:u32 body`.
/// The engine attaches the startup profile in section 14. The platform
/// appends empty section 15 only for a nonempty worker catalogue.
package struct Declarations {
    package var hasWorkers = false
    package var localKeys: [String] = []
    package var mediaQueries: [String] = []
    package var zoneDays: UInt16 = 0
    package var sessionKeys: [String] = []
    package var envVars: [String] = []
    /// The whole section 14 body: profile 0 is `[0]`; profile 1 carries the
    /// declared mount root, which the boot's section 13 must then match.
    package var startup: [UInt8] = [0]

    package init() {}

    package init(_ bytes: [UInt8]) {
        var r = Reader(bytes)
        var seen: [UInt8] = []
        while !r.done {
            let tag = r.u8()
            var body = Reader(r.raw(Int(r.u32())))
            seen.append(tag)
            switch tag {
            case 2: localKeys = (0..<body.u32()).map { _ in body.str() }
            case 6: mediaQueries = (0..<body.u32()).map { _ in body.str() }
            case 10: zoneDays = body.u16()
            case 11: sessionKeys = (0..<body.u32()).map { _ in body.str() }
            case 12: envVars = Self.environmentNames(&body)
            case 14: startup = body.bytes; continue
            case 15: hasWorkers = true
            default: fatal("declaration section \(tag) is not supported by this host")
            }
            if !body.done { fatal("declaration section \(tag) has trailing bytes") }
        }
        if seen != (hasWorkers ? [2, 6, 10, 11, 12, 14, 15] : [2, 6, 10, 11, 12, 14]) { fatal("unexpected declaration sections \(seen)") }
    }

    private static func environmentNames(_ body: inout Reader) -> [String] {
        let count = body.u32()
        var seen: Set<[UInt8]> = []
        var names: [String] = []
        for index in 0..<count {
            let bytes = body.raw(Int(body.u32()))
            guard let name = String(validating: bytes, as: UTF8.self) else {
                fatal("environment variable name at position \(index + 1) is not UTF-8")
            }
            let quoted = SpecSteps.quote(name).replacingOccurrences(of: "\0", with: "\\0")
            guard index < 64 else { fatal("more than 64 environment variables declared at \(quoted)") }
            guard (1...256).contains(bytes.count) else {
                fatal("environment variable name \(quoted) must be 1 to 256 UTF-8 bytes")
            }
            guard !bytes.contains(0), !bytes.contains(61), !bytes.starts(with: "ROC_".utf8) else {
                fatal("invalid environment variable name \(quoted)")
            }
            // POSIX names are bytes. Swift String equality treats canonically
            // equivalent spellings as equal, so use UTF-8 for identity.
            guard seen.insert(bytes).inserted else { fatal("environment variable \(quoted) is declared twice") }
            names.append(name)
        }
        return names
    }
}
