import Foundation

/// A spec's lowered steps and how far the run has got. The tool writes
/// them (`Spec.lower`): a `roc-spec 1` line, then `k<TAB>verb<TAB>field…`
/// per step, `k` from 1 (0 for setup), each field escaping `\`, tab and
/// line break. The host performs each step and, for an expectation,
/// prints its observation on standard output as `@k obs` and one `|line`
/// per fact; a step it cannot take prints `@k fail MESSAGE` and ends the
/// run. `@done` says every step ran. The tool compares; the host never
/// judges an expectation.
final class SpecSteps {
    struct Line { let k: Int; let verb: String; let fields: [String] }
    private let appPaths: [String]
    var lines: [Line] = []
    var next = 0
    /// The virtual clock, in milliseconds since 1970: what a timer's tick
    /// and the boot facts read. Only `advance-time` moves it, and it
    /// carries over a reload.
    var clock: Int64 = 0

    init(_ text: String, appDirectory: String? = nil) {
        if let appDirectory, appDirectory != "/" {
            let encoded = (NSURL(fileURLWithPath: appDirectory, isDirectory: false).absoluteString ?? "")
                .replacingOccurrences(of: "file://", with: "", options: .anchored)
            let escaped = SpecSteps.escape(appDirectory)
            let quoted = escaped.replacingOccurrences(of: "\"", with: "\\\"")
            appPaths = [encoded, quoted, escaped, appDirectory].filter { !$0.isEmpty }
        } else {
            appPaths = []
        }
        let rows = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard rows.first == "roc-spec 1" else { fatal("spec input must start with roc-spec 1") }
        for row in rows.dropFirst() {
            let parts = row.split(separator: "\t", omittingEmptySubsequences: false).map { SpecSteps.unescape(String($0)) }
            guard parts.count >= 2, let k = Int(parts[0]) else { fatal("malformed spec step \(SpecSteps.quote(row))") }
            lines.append(Line(k: k, verb: parts[1], fields: Array(parts.dropFirst(2))))
        }
    }

    func normalize(_ line: String) -> String {
        appPaths.reduce(line) { $0.replacingOccurrences(of: $1, with: "<app>") }
    }

    static func unescape(_ s: String) -> String {
        var out = ""
        var escaping = false
        for c in s {
            if escaping {
                out.append(c == "n" ? "\n" : c == "t" ? "\t" : c)
                escaping = false
            } else if c == "\\" {
                escaping = true
            } else {
                out.append(c)
            }
        }
        return out
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\t", with: "\\t").replacingOccurrences(of: "\n", with: "\\n")
    }

    /// A string, quoted with the escapes a spec reads.
    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t") + "\""
    }
}
