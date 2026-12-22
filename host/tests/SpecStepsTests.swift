import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum SpecStepsTests {
    static let cases: [Case] = [
        Case("SpecStepsTests.readsNumberVerbAndFields") {
            let spec = SpecSteps("roc-spec 1\n0\ttime\t25\n7\ttype\tlabel\\tvalue\t\n9\treload\n")
            let lines = spec.lines
            try check(lines.count == 3, "Expected three steps.")
            try check(lines[0].k == 0 && lines[0].verb == "time" && lines[0].fields == ["25"], "Decoded the wrong setup step.")
            try check(lines[1].k == 7 && lines[1].verb == "type" && lines[1].fields == ["label\tvalue", ""],
                      "Expected the escaped tab and empty field.")
            try check(lines[2].k == 9 && lines[2].verb == "reload" && lines[2].fields.isEmpty, "Decoded the wrong fieldless step.")
        },
        Case("SpecStepsTests.decodesEscapesBeforeCombiningMarks") {
            let newline = "first\n\u{0301}second"
            let tab = "first\t\u{0301}second"
            let encodedNewline = "first\\n\u{0301}second"
            let encodedTab = "first\\t\u{0301}second"
            let spec = SpecSteps("roc-spec 1\n1\tfind\t1\tfile-button\t" + encodedNewline + "\t" + encodedTab)
            try check(spec.lines[0].fields == ["1", "file-button", newline, tab],
                      "Expected both escaped separators to retain their combining marks.")
            try check(SpecSteps.escape(newline) == encodedNewline && SpecSteps.escape(tab) == encodedTab,
                      "Expected observations to escape both separators before their combining marks.")
            try check(SpecSteps.quote(newline + tab) == "\"" + encodedNewline + encodedTab + "\"",
                      "Expected quoted dumps to escape both separators before their combining marks.")
        },
        Case("SpecStepsTests.scratchCopyRefusesALink") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("file"), link = folder.appendingPathComponent("link")
            try Data("kept".utf8).write(to: file)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            // What a run that failed left behind.
            let left = TemporaryPath.of("spec")
            try FileManager.default.createDirectory(atPath: left + "/0", withIntermediateDirectories: true)
            let scratch = SpecScratch()
            defer { scratch.remove() }
            try check(scratch.copy(link.path)?.contains("not a symbolic link") == true, "A link was copied.")
            try check(scratch.rewrite(link.path, "new") != nil, "A link was rewritten.")
            try check(scratch.copy(file.path) == nil && scratch.rewrite(file.path, "new") == nil, "A file could not be copied and rewritten.")
            try check(try Data(contentsOf: file) == Data("kept".utf8), "The fixture changed.")
        },
        Case("SpecStepsTests.splitsSeparatorsAsBytes") {
            let spec = SpecSteps("roc-spec 1\n0\tout\t.macos/specs/photo\r\n1\tchoose\t\u{301}Choice\n")
            try check(spec.lines.count == 2, "Expected the CR in the path to stay before the row separator.")
            try check(spec.lines.first?.fields == [".macos/specs/photo\r"], "Expected the exact output path.")
            try check(spec.lines.last?.fields == ["\u{301}Choice"], "Expected a field with a leading combining mark.")
        },
        Case("SpecStepsTests.normalizesPrintedPaths") {
            let path = #"/tmp/my "app""#
            let spec = SpecSteps("roc-spec 1", appDirectory: path)
            try check(spec.normalize(SpecSteps.quote(path + "/assets/icon.png")) == SpecSteps.quote("<app>/assets/icon.png"),
                      "The quoted dump kept the absolute path.")
            try check(spec.normalize("file:///tmp/my%20%22app%22/tests/fixture") == "file://<app>/tests/fixture",
                      "The escaped file URL kept the absolute path.")
            try check(spec.normalize("ordinary text") == "ordinary text", "Unrelated text changed.")
        },
        Case("SpecStepsTests.escapeRoundTrip") {
            let field = "a\tb\nc\\d"
            let escaped = SpecSteps.escape(field)
            try check(escaped == #"a\tb\nc\\d"#, "Escaped the field incorrectly.")
            try check(SpecSteps.unescape(escaped) == field, "Failed to recover the original field.")
        },
    ]
}
