enum DeclarationsTests {
    static let cases: [Case] = [
        Case("DeclarationsTests.recordedTodosBoot") {
            let declarations = Declarations(try corpusBytes("todos-declarations.bin"))
            try check(declarations.localKeys == ["todos"], "The to-do list's storage key was not decoded.")
            try check(declarations.ports.isEmpty, "The to-do list declared no ports.")
            try check(declarations.mediaQueries.isEmpty, "The to-do list declared no media queries.")
            try check(declarations.zoneDays == 366, "Expected the engine's default zone span.")
            try check(declarations.sessionKeys.isEmpty, "The to-do list declared no session keys.")
            try check(declarations.startup == [0], "Expected the default startup profile.")
        },
    ]
}
