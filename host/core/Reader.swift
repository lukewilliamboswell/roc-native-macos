package struct Reader {
    let bytes: [UInt8]
    package private(set) var at = 0
    package init(_ bytes: [UInt8]) { self.bytes = bytes }

    package var remaining: Int { bytes.count - at }
    package var done: Bool { remaining == 0 }

    package mutating func u8() -> UInt8 {
        guard at < bytes.count else { fatal("command stream truncated") }
        defer { at += 1 }
        return bytes[at]
    }
    package mutating func u16() -> UInt16 { UInt16(u8()) | UInt16(u8()) << 8 }
    package mutating func u32() -> UInt32 {
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(u8()) << (8 * UInt32(i)) }
        return v
    }
    package mutating func u64() -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(u8()) << (8 * UInt64(i)) }
        return v
    }
    package mutating func raw(_ n: Int) -> [UInt8] {
        Array(slice(n))
    }

    private mutating func slice(_ n: Int) -> ArraySlice<UInt8> {
        guard n >= 0, n <= bytes.count - at else { fatal("command stream truncated") }
        defer { at += n }
        return bytes[at..<(at + n)]
    }

    package mutating func skip(_ n: Int) { _ = slice(n) }

    package mutating func str() -> String { String(decoding: slice(Int(u32())), as: UTF8.self) }

    /// `namespace:u8 [uri:str] prefix:str local:str`; the host uses the local name.
    package mutating func expandedName() -> String {
        if u8() == 4 { _ = str() }
        _ = str()
        return str()
    }

    /// `presence:u8 [value:str]`: nil when absent.
    package mutating func presence() -> String? { u8() == 1 ? str() : nil }
}
