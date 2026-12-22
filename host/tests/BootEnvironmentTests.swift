import Darwin
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum BootEnvironmentTests {
    private static func environment(_ bytes: [UInt8]) -> [[UInt8]: String]? {
        var frame = Reader(bytes)
        while !frame.done {
            let tag = frame.u8()
            var body = Reader(frame.raw(Int(frame.u32())))
            guard tag == 12 else { continue }
            precondition(body.u8() == 1)
            var found: [[UInt8]: String] = [:]
            for _ in 0..<body.u32() {
                let name = body.raw(Int(body.u32()))
                found[name] = body.str()
            }
            precondition(body.done)
            return found
        }
        return nil
    }

    static let cases: [Case] = [
        Case("BootEnvironmentTests.valuesAndLimits") {
            let empty = "MACOS_BOOT_TEST_EMPTY"
            let invalid = "MACOS_BOOT_TEST_INVALID"
            let tooLong = "MACOS_BOOT_TEST_TOO_LONG"
            let limit = "MACOS_BOOT_TEST_LIMIT"
            let missing = "MACOS_BOOT_TEST_MISSING"
            let prefixed = "MACOS_BOOT_TEST_PREFIXED"
            let original = "\u{feff}e\u{301}"
            let undeclared = "MACOS_BOOT_TEST_UNDECLARED"
            let saved = [empty, invalid, tooLong, limit, missing, prefixed, undeclared].map { name -> (String, UnsafeMutablePointer<CChar>?) in
                (name, name.withCString { getenv($0).flatMap { strdup($0) } })
            }
            defer {
                for (name, previous) in saved {
                    if let previous {
                        setenv(name, previous, 1)
                        free(previous)
                    } else {
                        unsetenv(name)
                    }
                }
            }
            let edge = String(repeating: "é", count: 16_384)
            try check(setenv(empty, "", 1) == 0, "Could not set the empty test value.")
            let bad: [CChar] = [-1, 0]
            try check(bad.withUnsafeBufferPointer { setenv(invalid, $0.baseAddress!, 1) } == 0, "Could not set the invalid test value.")
            try check(setenv(tooLong, edge + "x", 1) == 0, "Could not set the oversized test value.")
            try check(setenv(limit, edge, 1) == 0, "Could not set the boundary test value.")
            try check(setenv(prefixed, original, 1) == 0, "Could not set the prefixed test value.")
            try check(setenv(undeclared, "synthetic", 1) == 0, "Could not set the undeclared test value.")
            try check(unsetenv(missing) == 0, "Could not unset the missing test value.")
            var declarations = Declarations()
            declarations.envVars = [empty, invalid, tooLong, limit, missing]
            let found = environment(bootBytes(declarations))
            try check(found == [Array(empty.utf8): "", Array(limit.utf8): edge], "Boot must include only valid declared values within the byte limit.")
            declarations.envVars.append(prefixed)
            let value = environment(bootBytes(declarations))?[Array(prefixed.utf8)]
            try check(value.map { Array($0.utf8) } == Array(original.utf8),
                      "Boot changed a leading U+FEFF or the exact spelling of a combining accent.")
            let spec = [Array(empty.utf8): "from setup", Array(limit.utf8): edge + "x", Array(undeclared.utf8): "from setup"]
            try check(environment(bootBytes(declarations, specEnvironment: spec)) == [Array(empty.utf8): "from setup"],
                      "Spec boot must use only declared setup values within the byte limit.")
            try check(environment(bootBytes(declarations, mounting: false)) == nil,
                      "An environment refresh must omit all boot variables.")
        },
    ]
}
