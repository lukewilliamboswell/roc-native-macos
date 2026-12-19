enum ReaderTests {
    static let cases: [Case] = [
        Case("ReaderTests.widthsAndString") {
            var reader = Reader([
                0xa5,
                0x34, 0x12,
                0x78, 0x56, 0x34, 0x12,
                0xef, 0xcd, 0xab, 0x90, 0x78, 0x56, 0x34, 0x12,
                0xde, 0xad,
            ])
            try check(reader.u8() == 0xa5, "Read the wrong byte.")
            try check(reader.u16() == 0x1234, "Read the wrong U16.")
            try check(reader.u32() == 0x12345678, "Read the wrong U32.")
            try check(reader.u64() == 0x1234567890abcdef, "Read the wrong U64.")
            try check(reader.raw(2) == [0xde, 0xad] && reader.done, "Read the wrong raw bytes.")

            var bytes: [UInt8] = []
            putStr(&bytes, "Roc 🐦")
            putStr(&bytes, "")
            try check(bytes.prefix(4).elementsEqual([8, 0, 0, 0]), "Expected a UTF-8 byte length.")
            var strings = Reader(bytes)
            try check(strings.str() == "Roc 🐦", "Failed to round-trip a UTF-8 string.")
            try check(strings.str().isEmpty && strings.done, "Failed to round-trip an empty string.")
        },
        Case("ReaderTests.truncatedWidth", fatalMessage: "command stream truncated") {
            var reader = Reader([0x42, 0x00, 0x00])
            _ = reader.u32()
        },
        Case("ReaderTests.truncatedString", fatalMessage: "command stream truncated") {
            var reader = Reader([2, 0, 0, 0, 0x41])
            _ = reader.str()
        },
    ]
}
