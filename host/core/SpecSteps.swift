import Foundation

/// A spec's lowered steps and how far the run has got. The tool writes
/// them (`Spec.lower`): a `roc-spec 1` line, then `k<TAB>verb<TAB>field…`
/// per step, `k` from 1 (0 for setup), each field escaping `\`, tab and
/// line break. The host performs each step and, for an expectation,
/// prints its observation on standard output as `@k obs` and one `|line`
/// per fact; a step it cannot take prints `@k fail MESSAGE` and ends the
/// run, or `@k lost-drag MESSAGE` when macOS lost the drag of a window's edge. `@done` marks the end of a run. The tool compares; the host never
/// judges an expectation.
package final class SpecSteps {
    package struct Line {
        package let k: Int
        package let verb: String
        package let fields: [String]

        /// These steps inspect or wait for the work of the previous action.
        package var startsWork: Bool {
            switch verb {
            case "dump", "menu-bar", "tree", "focused", "tab-order", "accessible", "accessibility", "find", "list-sort", "workers", "observe-stored", "observe-saved", "observe-clipboard", "observe-notifications", "observe-printed", "handles", "effects", "announcements", "media-subscriptions", "metrics", "work", "screenshot",
                 "observe-date", "observe-time", "tokens", "completions", "probe", "surfaces", "audio-status", "tone", "eq", "snapshot", "history", "sources",
                 "av-timing", "expect-exit", "hold-answers", "await-work", "mark-av-timing", "phase", "stats", "window",
                 "require-metal", "require-slices", "require-av-timing":
                return false
            default:
                return true
            }
        }
    }

    package static let omittedWorkSource = "[source omitted to fit spec input limit]"

    package var hasWorkAction = false
    // An action can remove the window that performed it. Preserve its
    // counters when it leaves the live window list, including on reload.
    package var retiredWork = WorkCounters()
    /// The work of every request that a page of this spec made.
    package let requestWork = RequestCounts()
    /// The part of it that the main thread knows of, which steps are judged by.
    package let knownWork = RequestCounts()
    private var workBaseline = WorkCounters()
    package private(set) var measuredWork: WorkCounters?
    // A request can go on after the measurement of its action. That part is
    // `unjudged` until a later measurement takes it.
    private var requestsBegan = WorkCounters(), requestsMeasured: WorkCounters?, unjudged = WorkCounters()
    /// `unjudged` with the work of which the main thread has not heard.
    private var unfinished = WorkCounters()
    package var workSource: (file: String, test: String)?
    package var measuredSource: (line: Int64, column: Int64, text: String)?
    package var capturedWorkStart: SpecStepStart?

    private let appPaths: [String]
    package var lines: [Line] = []
    package var environment: [[UInt8]: String] = [:]
    package var next = 0
    /// How many of the next steps follow without a wait, as when a person
    /// types faster than the app answers.
    package var atOnce = 0
    package var captureDirectory: String?
    package var captureFailure = false
    package let scratch = SpecScratch()
    /// The app that promises files in a drag, which the harness plays.
    package var sender: AnyObject?
    package var nativeInteractionFailure: String?
    package var announcements: [(text: String, politeness: Announcer.Politeness)] = []
    /// The virtual clock, in milliseconds since 1970: what a timer's tick
    /// and the boot facts read. Only `advance-time` moves it, and it
    /// carries over a reload.
    package let clock = SpecClock()

    private func workAfterMeasurement(until now: WorkCounters) -> WorkCounters {
        requestsMeasured.map { WorkCounters.delta(from: $0, to: now) } ?? unjudged
    }

    /// An action starts. `work` is what the host has done so far, without its
    /// requests.
    package func beginAction(_ work: WorkCounters) {
        let now = knownWork.read()
        unfinished = unmeasuredWork()
        unjudged = workAfterMeasurement(until: now)
        (workBaseline, requestsBegan, requestsMeasured) = (work, now, nil)
        measuredWork = nil
        measuredSource = nil
    }

    /// The work of the action so far. It stays the same until `measureAgain`.
    package func measure(_ work: WorkCounters) -> WorkCounters {
        if let measuredWork { return measuredWork }
        let now = knownWork.read()
        var moved = WorkCounters.delta(from: workBaseline, to: work)
        moved.add(WorkCounters.delta(from: requestsBegan, to: now))
        moved.add(unjudged)
        requestsMeasured = now
        measuredWork = moved
        return moved
    }

    package func measureAgain() { measuredWork = nil }

    /// What requests did that no measurement has, at the end of the spec. One that
    /// never answers can't hide its work, so it is here too.
    package func unmeasuredWork() -> WorkCounters {
        requestsMeasured.map { WorkCounters.delta(from: $0, to: requestWork.read()) } ?? unfinished
    }

    package init(_ text: String, appDirectory: String? = nil) {
        if let appDirectory, appDirectory != "/" {
            let encoded = (NSURL(fileURLWithPath: appDirectory, isDirectory: false).absoluteString ?? "")
                .replacingOccurrences(of: "file://", with: "", options: .anchored)
            let escaped = SpecSteps.escape(appDirectory)
            let quoted = SpecSteps.escape(appDirectory, quotes: true)
            appPaths = [encoded, quoted, escaped, appDirectory].filter { !$0.isEmpty }
        } else {
            appPaths = []
        }
        // Protocol separators are bytes. A field ending in CR can touch
        // the newline separator without becoming part of it.
        let rows = Array(text.utf8).split(separator: UInt8(ascii: "\n"))
        guard let first = rows.first, String(decoding: first, as: UTF8.self) == "roc-spec 1" else {
            fatal("spec input must start with roc-spec 1")
        }
        for row in rows.dropFirst() {
            let parts = row.split(separator: UInt8(ascii: "\t"), omittingEmptySubsequences: false)
                .map { SpecSteps.unescape(String(decoding: $0, as: UTF8.self)) }
            guard parts.count >= 2, let k = Int(parts[0]) else {
                fatal("malformed spec step \(SpecSteps.quote(String(decoding: row, as: UTF8.self)))")
            }
            lines.append(Line(k: k, verb: parts[1], fields: Array(parts.dropFirst(2))))
        }
    }

    package func normalize(_ line: String) -> String {
        appPaths.reduce(line) { $0.replacingOccurrences(of: $1, with: "<app>") }
    }

    // Escape sequences are ASCII bytes. A combining mark after an escape
    // letter must stay separate from that letter.
    static func unescape(_ s: String) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(s.utf8.count)
        var escaping = false
        for byte in s.utf8 {
            if escaping {
                switch byte {
                case UInt8(ascii: "n"): out.append(UInt8(ascii: "\n"))
                case UInt8(ascii: "t"): out.append(UInt8(ascii: "\t"))
                default: out.append(byte)
                }
                escaping = false
            } else if byte == UInt8(ascii: "\\") {
                escaping = true
            } else {
                out.append(byte)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    package static func escape(_ s: String, quotes: Bool = false) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(s.utf8.count)
        for byte in s.utf8 {
            let escaped: UInt8
            switch byte {
            case UInt8(ascii: "\n"): escaped = UInt8(ascii: "n")
            case UInt8(ascii: "\t"): escaped = UInt8(ascii: "t")
            case UInt8(ascii: "\\"): escaped = byte
            case UInt8(ascii: "\"") where quotes: escaped = byte
            default:
                out.append(byte)
                continue
            }
            out.append(UInt8(ascii: "\\"))
            out.append(escaped)
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// A string, quoted with the escapes a spec reads.
    package static func quote(_ s: String) -> String {
        "\"" + escape(s, quotes: true) + "\""
    }

    /// A value as a bare word when it is one (`secondary-label`,
    /// `line:1:separator`, `64`), and quoted otherwise.
    package static func atom(_ s: String) -> String {
        let plain = !s.isEmpty && s.unicodeScalars.allSatisfy { c in
            (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9") || c == "-" || c == ":" || c == "." || c == "_"
        }
        return plain ? s : quote(s)
    }

    /// `value` to `places` decimal places, without a negative zero.
    package static func decimal(_ value: Double, _ places: Int = 1) -> String {
        var factor = 1.0
        for _ in 0..<places { factor *= 10 }
        let n = Int((value * factor).rounded())
        let whole = abs(n) / Int(factor), part = abs(n) % Int(factor)
        let digits = String(part)
        return "\(n < 0 ? "-" : "")\(whole).\(String(repeating: "0", count: places - digits.count))\(digits)"
    }
}
