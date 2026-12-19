/// What the program declared it reads at boot (design.md, Appendix B, Boot):
/// sections 2, 5, 6, 10, 11 and 14 as `tag:u8 len:u32 body`. Section 12
/// (protocol facts) is not appended by this platform's root.
struct Declarations {
    var localKeys: [String] = []
    var mediaQueries: [String] = []
    var zoneDays: UInt16 = 0
    var sessionKeys: [String] = []
    /// The whole section 14 body: profile 0 is `[0]`; profile 1 carries the
    /// declared mount root, which the boot's section 13 must then match.
    var startup: [UInt8] = [0]
    /// Section 5: the ports the program declares (Ports.swift).
    var ports: [PortDeclaration] = []

    init(_ bytes: [UInt8]) {
        var r = Reader(bytes)
        var seen: [UInt8] = []
        while !r.done {
            let tag = r.u8()
            var body = Reader(r.raw(Int(r.u32())))
            seen.append(tag)
            switch tag {
            case 2: localKeys = (0..<body.u32()).map { _ in body.str() }
            case 5: ports = (0..<body.u32()).map { _ in PortDeclaration(name: body.str(), kind: body.u8(), delivery: body.u8(), bound: body.u32()) }
            case 6: mediaQueries = (0..<body.u32()).map { _ in body.str() }
            case 10: zoneDays = body.u16()
            case 11: sessionKeys = (0..<body.u32()).map { _ in body.str() }
            case 14: startup = body.bytes; continue
            default: fatal("declaration section \(tag) is not supported by this host")
            }
            if !body.done { fatal("declaration section \(tag) has trailing bytes") }
        }
        if seen != [2, 5, 6, 10, 11, 14] { fatal("unexpected declaration sections \(seen)") }
    }
}

/// A port the program declares (declaration section 5): its name, its shape
/// (1 command, 2 call, 3 subscription) and, for a subscription, how its
/// undelivered messages wait (delivery 1 `Every(bound)`, 2 `Latest`).
struct PortDeclaration: Equatable {
    let name: String
    let kind: UInt8
    let delivery: UInt8
    let bound: UInt32
}
