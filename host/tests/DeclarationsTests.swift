@testable import HostCore
@testable import HostTestSupport

@MainActor
enum DeclarationsTests {
    private static func environment(_ names: [String]) -> [UInt8] {
        environmentBytes(names.map { Array($0.utf8) })
    }

    private static func environmentBytes(_ names: [[UInt8]]) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putU32(&body, UInt32(names.count))
        for name in names {
            Wire.putU32(&body, UInt32(name.count))
            body += name
        }
        var section: [UInt8] = [12]
        Wire.putU32(&section, UInt32(body.count))
        return section + body
    }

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
            let variables = ["APP_FLAG", "app_flag", "APP_é", "APP_e\u{0301}",
                             "\u{feff}APP_FLAG", "\u{feff}ROC_APPEARANCE"]
            bytes += environment(variables)
            bytes += [14, 1, 0, 0, 0, 0]
            let declarations = Declarations(bytes)
            try check(declarations.localKeys == ["todos"], "The to-do list's storage key was not decoded.")
            try check(declarations.mediaQueries.isEmpty, "The to-do list declared no media queries.")
            try check(declarations.zoneDays == 366, "Expected the engine's default zone span.")
            try check(declarations.sessionKeys.isEmpty, "The to-do list declared no session keys.")
            let names = declarations.envVars.map { Array($0.utf8) }
            try check(names == variables.map { Array($0.utf8) },
                      "The declared environment names and their exact spelling should be preserved.")
            try check(declarations.startup == [0], "Expected the default startup profile.")
        },
        Case("DeclarationsTests.tooManyEnvironmentNames", fatalMessage: "more than 64 environment variables declared at \"APP_65\"") {
            _ = Declarations(environment((1...65).map { "APP_\($0)" }))
        },
        Case("DeclarationsTests.emptyEnvironmentName", fatalMessage: "environment variable name \"\" must be 1 to 256 UTF-8 bytes") {
            _ = Declarations(environment([""]))
        },
        Case("DeclarationsTests.longEnvironmentName", fatalMessage: "must be 1 to 256 UTF-8 bytes") {
            _ = Declarations(environment([String(repeating: "é", count: 129)]))
        },
        Case("DeclarationsTests.duplicateEnvironmentName", fatalMessage: "environment variable \"APP_FLAG\" is declared twice") {
            _ = Declarations(environment(["APP_FLAG", "APP_FLAG"]))
        },
        Case("DeclarationsTests.environmentNameWithEquals", fatalMessage: "invalid environment variable name \"APP=FLAG\"") {
            _ = Declarations(environment(["APP=FLAG"]))
        },
        Case("DeclarationsTests.environmentNameWithNul", fatalMessage: "invalid environment variable name") {
            _ = Declarations(environment(["APP\0FLAG"]))
        },
        Case("DeclarationsTests.reservedEnvironmentName", fatalMessage: "invalid environment variable name \"ROC_APPEARANCE\"") {
            _ = Declarations(environment(["ROC_APPEARANCE"]))
        },
        Case("DeclarationsTests.invalidEnvironmentNameUtf8", fatalMessage: "environment variable name at position 1 is not UTF-8") {
            _ = Declarations(environmentBytes([[0xff]]))
        },
    ]
}
