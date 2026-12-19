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
