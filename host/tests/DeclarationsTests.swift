@MainActor
enum DeclarationsTests {
    static let cases: [Case] = [
        Case("DeclarationsTests.unknownSection", fatalMessage: "declaration section 99 is not supported by this host") {
            _ = Declarations([99, 0, 0, 0, 0])
        },
        Case("DeclarationsTests.truncatedSection", fatalMessage: "command stream truncated") {
            _ = Declarations([2, 5, 0, 0, 0, 0, 0, 0, 0])
        },
        Case("DeclarationsTests.rejectsLegacyPorts", fatalMessage: "declaration section 5 is not supported by this host") {
            _ = Declarations(try corpusBytes("todos-declarations.bin"))
        },
        Case("DeclarationsTests.platformBoot") {
            var keys: [UInt8] = []
            Wire.putU32(&keys, 1)
            Wire.putStr(&keys, "todos")
            var bytes: [UInt8] = [2]
            Wire.putU32(&bytes, UInt32(keys.count))
            bytes += keys
            bytes += [6, 4, 0, 0, 0, 0, 0, 0, 0]
            bytes += [10, 2, 0, 0, 0, 0x6e, 1]
            bytes += [11, 4, 0, 0, 0, 0, 0, 0, 0]
            bytes += [14, 1, 0, 0, 0, 0]
            let declarations = Declarations(bytes)
            try check(declarations.localKeys == ["todos"], "The to-do list's storage key was not decoded.")
            try check(declarations.mediaQueries.isEmpty, "The to-do list declared no media queries.")
            try check(declarations.zoneDays == 366, "Expected the engine's default zone span.")
            try check(declarations.sessionKeys.isEmpty, "The to-do list declared no session keys.")
            try check(declarations.startup == [0], "Expected the default startup profile.")
        },
    ]
}
