/// Read only committed data. This runs on roc-observe, never on AppKit's
/// thread. Keep the same nearest-rank definition as the capture queries.
struct ObserveSummary {
    let db: SqliteLibrary

    static func incomplete(_ path: String, status: String) -> String {
        "roc-native-macos: observatory capture incomplete\n  file          \(path)\n  status        \(status)\n"
    }

    func render(completing: Bool = false) throws -> String {
        let info = try db.prepare("""
            SELECT (SELECT value FROM metadata WHERE key='capture_path'),
                   (SELECT value FROM metadata WHERE key='final_state'),
                   (SELECT value FROM metadata WHERE key='detail'),
                   (SELECT value FROM metadata WHERE key='pressure'),
                   (SELECT exited_ns FROM threads WHERE role='ui' ORDER BY id LIMIT 1),
                   rows_written, output_bytes, waits, wait_ns,
                   (SELECT value FROM metadata WHERE key='roc_peak_bytes'),
                   (SELECT MAX(working_set) FROM samples),
                   (SELECT MAX(private_bytes) FROM samples)
            FROM recorder_health
            """)
        guard try info.step(), let path = try info.text(0), let storedState = try info.text(1),
              let detail = try info.text(2), let pressure = try info.text(3),
              let duration = info.integer(4), let count = info.integer(5), let bytes = info.integer(6),
              let waits = info.integer(7), let delay = info.integer(8) else { throw ObserveRecord.Malformed() }
        // A clean status is published only if the final transaction
        // commits. The writer discards this text on failure or timeout.
        let status = completing && storedState == "recording" ? "complete" : storedState
        if status == "recorder_failed" { return Self.incomplete(path, status: status) }
        if status == "app_crashed" { return "roc-native-macos: observatory capture at \(path)\n" }

        var losses: [String] = []
        var summaryLost = false
        var detailLost: [String] = []
        var detailPressure = false
        let gaps = try db.prepare("""
            SELECT family, dropped, required_detail, rows_recorded
            FROM measurement_status WHERE dropped > 0 ORDER BY family
            """)
        while try gaps.step() {
            guard let family = try gaps.text(0), let lost = gaps.integer(1) else { throw ObserveRecord.Malformed() }
            losses.append("\(Self.grouped(lost)) from \(family)")
            if family == "ticks" || family == "turns" { summaryLost = true }
            if try gaps.text(2) == "full" {
                detailLost.append("\(Self.grouped(lost)) from \(family)")
                if let written = gaps.integer(3), lost > written { detailPressure = true }
            }
        }
        let state = losses.isEmpty ? status : "\(status), lost \(losses.joined(separator: ", "))"
        var output = """
            roc-native-macos: observatory capture saved
              file          \(path)
              recorded      \(Self.seconds(duration)), \(detail) detail, \(Self.grouped(count)) rows, \(ObserveSummary.decimal(bytes, perWhole: 1 << 20, places: 1)) MiB
              status        \(state)

            """
        if summaryLost { output += "  summary lost  tick or turn counts may be low\n" }
        if !detailLost.isEmpty { output += "  detail lost   \(detailLost.joined(separator: ", "))\n" }
        if detailPressure { output += "  advice        use a sparser sample=N or a lower detail level\n" }
        if pressure == "wait" && waits > 0 {
            let times = waits == 1 ? "time" : "times"
            output += "  pressure      wait: producers waited \(Self.grouped(waits)) \(times), \(Self.seconds(delay)) in all\n"
        }
        var peaks: [String] = []
        if let resident = info.integer(10), resident > 0 {
            peaks.append("peak resident size \(Self.grouped(resident)) bytes")
        }
        if let footprint = info.integer(11), footprint > 0 {
            peaks.append("peak footprint \(Self.grouped(footprint)) bytes")
        }
        if let peak = info.integer(9), peak > 0 {
            peaks.append("peak Roc heap \(Self.grouped(peak)) bytes")
        }
        if !peaks.isEmpty {
            output += "  memory        \(peaks.joined(separator: ", "))\n"
        }
        let ticks = try timing("ticks", "tick")
        let turns = try timing("turns", "turn")
        let syncs = try timing("syncs", "sync")
        let inputs = try timing("input", "input", duration: "painted_ns - received_ns")
        if !ticks.isEmpty || !turns.isEmpty || !syncs.isEmpty || !inputs.isEmpty {
            output += "\n             count        p50        p95        max\n" + ticks + turns + syncs + inputs
        }
        if !turns.isEmpty {
            let slowest = try db.prepare("""
                SELECT end_ns - start_ns, kind, node, handler FROM turns
                ORDER BY (end_ns - start_ns) DESC, id ASC LIMIT 1
                """)
            guard try slowest.step(), let length = slowest.integer(0), let kind = try slowest.text(1),
                  let node = slowest.integer(2), let handler = slowest.integer(3) else { throw ObserveRecord.Malformed() }
            output += "\n  slowest turn  \(Self.milliseconds(length))  \(kind), node \(node) handler \(handler)\n"
        }
        if !syncs.isEmpty {
            let slowest = try db.prepare("""
                SELECT end_ns - start_ns, window_id, changed, removed, full_sync FROM syncs
                ORDER BY (end_ns - start_ns) DESC, id LIMIT 1
                """)
            guard try slowest.step(), let length = slowest.integer(0), let window = slowest.integer(1),
                  let changed = slowest.integer(2), let removed = slowest.integer(3),
                  let full = slowest.integer(4) else { throw ObserveRecord.Malformed() }
            let path = full == 0 ? "no layout" : "layout"
            output += "  slowest sync  \(Self.milliseconds(length))  window \(window), \(path), " +
                "\(Self.grouped(changed)) changed, \(Self.grouped(removed)) removed\n"
        }
        let budget = try db.prepare("""
            SELECT (SELECT COUNT(*) FROM findings), worst.sync_id, worst.op, worst.value, worst.per_node
            FROM measurement_status AS m
            LEFT JOIN (
                SELECT sync_id, op, value, per_node FROM findings
                ORDER BY 1.0 * value / per_node DESC, sync_id, id LIMIT 1
            ) AS worst ON 1
            WHERE m.family='findings' AND m.status IN ('partial', 'complete')
            """)
        if try budget.step(), let count = budget.integer(0) {
            output += "  sentry        \(Self.grouped(count)) " + (count == 1 ? "finding" : "findings")
            if let id = budget.integer(1), let op = try budget.text(2),
               let value = budget.integer(3), let limit = budget.integer(4) {
                output += ", worst sync \(id), \(op) \(Self.grouped(value)) (allowed \(Self.grouped(limit)))"
            }
            output += "\n"
        }
        let effects = try db.prepare("""
            SELECT COUNT(*), SUM(event='requested'), SUM(event='delivered'),
                   SUM(event='cancelled'), SUM(event='timed-out') FROM effects
            """)
        if try effects.step(), let rows = effects.integer(0), rows > 0 {
            guard let requested = effects.integer(1), let delivered = effects.integer(2),
                  let cancelled = effects.integer(3), let timedOut = effects.integer(4) else { throw ObserveRecord.Malformed() }
            output += "  effects       \(Self.grouped(requested)) requested, \(Self.grouped(delivered)) delivered, " +
                "\(Self.grouped(cancelled)) cancelled, \(Self.grouped(timedOut)) timed out\n"
        }
        let jobs = try db.prepare("""
            SELECT COUNT(*), SUM(outcome='ok'), SUM(run_ns), MAX(run_ns) FROM worker_jobs
            """)
        if try jobs.step(), let count = jobs.integer(0), count > 0 {
            guard let ok = jobs.integer(1), let total = jobs.integer(2),
                  let longest = jobs.integer(3) else { throw ObserveRecord.Malformed() }
            let noun = count == 1 ? "job" : "jobs"
            output += "  workers       \(Self.grouped(count)) \(noun), \(Self.grouped(ok)) ok, " +
                "\(Self.milliseconds(total)) run, \(Self.milliseconds(longest)) longest\n"
        }
        let frames = try db.prepare("SELECT COUNT(*), SUM(skipped), MAX(draw_ns) FROM surface_frames")
        if try frames.step(), let count = frames.integer(0), count > 0 {
            guard let skipped = frames.integer(1), let longest = frames.integer(2) else { throw ObserveRecord.Malformed() }
            output += "  frames        \(Self.grouped(count)) total, \(Self.grouped(skipped)) skipped, " +
                "\(Self.milliseconds(longest)) longest draw\n"
        }
        return output + "  Run `roc run macos observe CAPTURE` to read it.\n"
    }

    private func timing(_ table: String, _ label: String, duration: String = "end_ns - start_ns") throws -> String {
        let query = try db.prepare("""
            WITH ranked AS (
                SELECT \(duration) AS ns,
                       ROW_NUMBER() OVER (ORDER BY \(duration), id) AS ordinal,
                       COUNT(*) OVER () AS n
                FROM \(table) WHERE \(duration) IS NOT NULL
            )
            SELECT COUNT(*), MAX(CASE WHEN ordinal = (n + 1) / 2 THEN ns END),
                   MAX(CASE WHEN ordinal = (95 * n + 99) / 100 THEN ns END), MAX(ns) FROM ranked
            """)
        guard try query.step(), let count = query.integer(0) else { throw ObserveRecord.Malformed() }
        // The aggregate still returns a row on an empty table. Statement
        // checks sqlite3_column_type before reading any of these columns.
        guard let median = query.integer(1), let p95 = query.integer(2), let maximum = query.integer(3) else {
            if count == 0 { return "" }
            throw ObserveRecord.Malformed()
        }
        var row = "  \(label)" + Self.column(Self.grouped(count), width: 12)
        for value in [median, p95, maximum] { row += Self.column(Self.milliseconds(value), width: 11) }
        return row + "\n"
    }

    static func milliseconds(_ ns: Int64) -> String {
        ObserveSummary.decimal(ns / 1000, perWhole: 1000, places: 2) + " ms"
    }

    private static func seconds(_ ns: Int64) -> String {
        ObserveSummary.decimal(ns / 1000, perWhole: 1_000_000, places: 1) + " s"
    }

    private static func column(_ value: String, width: Int) -> String {
        String(repeating: " ", count: max(1, width - value.utf8.count)) + value
    }

    static func grouped(_ count: Int64) -> String {
        if count < 1000 { return String(count) }
        let part = String(count % 1000)
        return grouped(count / 1000) + "," + String(repeating: "0", count: 3 - part.utf8.count) + part
    }
}

extension ObserveSummary {
    /// Round nonnegative measurements without converting to Double or
    /// multiplying the full count (which may be near Int64.max).
    nonisolated static func decimal(_ count: Int64, perWhole unit: Int64, places: Int) -> String {
        let scale: Int64 = places == 1 ? 10 : 100
        let fraction = (count % unit * scale + unit / 2) / unit
        let digits = String(fraction % scale)
        return String(count / unit + fraction / scale) + "." +
            String(repeating: "0", count: places - digits.utf8.count) + digits
    }
}
