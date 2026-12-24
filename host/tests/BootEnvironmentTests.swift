import Foundation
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

    private static func sections(_ bytes: [UInt8]) -> [(tag: UInt8, body: [UInt8])] {
        var frame = Reader(bytes)
        var found: [(tag: UInt8, body: [UInt8])] = []
        while !frame.done {
            let tag = frame.u8()
            found.append((tag, frame.raw(Int(frame.u32()))))
        }
        return found
    }

    static let cases: [Case] = [
        Case("BootEnvironmentTests.appCannotTellASpec") {
            var declarations = Declarations()
            declarations.localKeys = ["MACOS_BOOT_TEST_KEY"]
            declarations.sessionKeys = ["MACOS_BOOT_TEST_KEY"]
            declarations.envVars = ["MACOS_BOOT_TEST_FLAG"]
            let previous = getenv("MACOS_BOOT_TEST_FLAG").flatMap { strdup($0) }
            defer {
                if let previous {
                    setenv("MACOS_BOOT_TEST_FLAG", previous, 1)
                    free(previous)
                } else {
                    unsetenv("MACOS_BOOT_TEST_FLAG")
                }
            }
            try check(setenv("MACOS_BOOT_TEST_FLAG", "on", 1) == 0, "Could not set the test value.")
            for mounting in [true, false] {
                let launched = sections(bootBytes(declarations, now: 1_000, mounting: mounting))
                let driven = sections(bootBytes(declarations, now: 1_000,
                                                specEnvironment: [Array("MACOS_BOOT_TEST_FLAG".utf8): "on"], mounting: mounting))
                try check(launched.map(\.tag) == driven.map(\.tag), "A spec gives an app other boot sections than a launch.")
                // The seed differs at every mount.
                for (live, spec) in zip(launched, driven) where live.tag != 8 {
                    try check(live.body == spec.body, "Boot section \(live.tag) tells an app that a spec is running.")
                }
            }
        },
        Case("BootEnvironmentTests.regions") {
            func region(_ name: String) throws -> (digits: [String], signs: [String], sizes: [UInt8], patterns: [String], months: [String], halves: [String]) {
                var body = Reader(Region.bytes(Locale(identifier: name)))
                func words(_ count: Int) -> [String] { (0..<count).map { _ in body.str() } }
                let found = (words(10), words(3), body.raw(3), words(2), words(12), words(2))
                try check(body.done, "The region \(name) has bytes after its end.")
                return found
            }
            try check(Region.setSpec("en-ES") && Region.setSpec("zh-Hant-TW") && !Region.setSpec("en-QQ") && !Region.setSpec("qq-DE") && !Region.setSpec("") && Region.setSpec("en-US"),
                      "A spec can't name each region that macOS formats, or can name another.")
            let german = try region("de_DE"), indian = try region("en_IN"), egyptian = try region("ar_EG")
            try check(german.signs == [",", ".", "-"] && german.sizes == [3, 0, 1] && german.patterns == ["dd.MM.y", "HH:mm"],
                      "Germany: \(german)")
            try check(german.digits == (0...9).map(String.init) && german.months.count == 12 && german.halves == ["AM", "PM"], "Germany: \(german)")
            try check(indian.sizes == [3, 2, 1] && indian.patterns[0] == "d MMM y", "India: \(indian)")
            try check(egyptian.digits[1] == "\u{661}" && egyptian.signs[0] == "\u{66b}", "Egypt: \(egyptian)")
        },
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
