@testable import HostCore
@testable import HostTestSupport

@MainActor
enum WireTests {
    static let cases: [Case] = [
        Case("WireTests.littleEndianWidths") {
            var bytes: [UInt8] = []
            Wire.putU16(&bytes, 0x1234)
            Wire.putU32(&bytes, 0x56789abc)
            Wire.putU64(&bytes, 0x1234567890abcdef)
            Wire.putI64(&bytes, -256)
            try check(bytes == [0x34, 0x12, 0xbc, 0x9a, 0x78, 0x56,
                                0xef, 0xcd, 0xab, 0x90, 0x78, 0x56, 0x34, 0x12,
                                0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff], "Wrote incorrect wire bytes.")
            var reader = Reader(bytes)
            try check(reader.u16() == 0x1234, "Failed to round-trip U16.")
            try check(reader.u32() == 0x56789abc, "Failed to round-trip U32.")
            try check(reader.u64() == 0x1234567890abcdef, "Failed to round-trip U64.")
            try check(Int64(bitPattern: reader.u64()) == -256 && reader.done, "Failed to round-trip I64.")
        },
        Case("WireTests.utf8AndEmptyStrings") {
            var bytes: [UInt8] = []
            Wire.putStr(&bytes, "Roc 🐦")
            Wire.putStr(&bytes, "")
            try check(bytes == [8, 0, 0, 0, 0x52, 0x6f, 0x63, 0x20, 0xf0, 0x9f, 0x90, 0xa6, 0, 0, 0, 0],
                      "Wrote an incorrect UTF-8 byte length or payload.")
            var reader = Reader(bytes)
            try check(reader.str() == "Roc 🐦", "Failed to round-trip the UTF-8 string.")
            try check(reader.str().isEmpty && reader.done, "Failed to round-trip the empty string.")
        },
    ]
}
