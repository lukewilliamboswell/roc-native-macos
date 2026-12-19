/// What the program declared it reads at boot (design.md, Appendix B, Boot):
/// the platform attaches sections 2, 6, 10 and 11 as `tag:u8 len:u32 body`.
/// The engine attaches the startup profile in section 14. The platform
/// appends empty section 15 only for a nonempty worker catalogue.
struct Declarations {
    var hasWorkers = false
    var localKeys: [String] = []
    var mediaQueries: [String] = []
    var zoneDays: UInt16 = 0
    var sessionKeys: [String] = []
    /// The whole section 14 body: profile 0 is `[0]`; profile 1 carries the
    /// declared mount root, which the boot's section 13 must then match.
    var startup: [UInt8] = [0]

    init() {}

    init(_ bytes: [UInt8]) {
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
            case 14: startup = body.bytes; continue
            case 15: hasWorkers = true
            default: fatal("declaration section \(tag) is not supported by this host")
            }
            if !body.done { fatal("declaration section \(tag) has trailing bytes") }
        }
        if seen != (hasWorkers ? [2, 6, 10, 11, 14, 15] : [2, 6, 10, 11, 14]) { fatal("unexpected declaration sections \(seen)") }
    }
}
