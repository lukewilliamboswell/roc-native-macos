import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum ObserveTests {
    private static func inDirectory(_ action: (String) throws -> Void) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        try action(directory.path)
    }

    private static func query(_ db: SqliteLibrary, _ sql: String) throws -> String? {
        let statement = try db.prepare(sql)
        return try statement.step() ? statement.text(0) : nil
    }

    private static func record(_ options: Settings.Observation) throws -> Observe {
        try Observe(options: options, onFailure: { print($0) }, onLimit: {})
    }

    private static func refuse(_ path: String) throws {
        do {
            _ = try ObserveOutput.reserve(path)
            try check(false, "The recorder unexpectedly created \(path).")
        } catch is ObserveOutput.Failure {}
    }

    static let cases: [Case] = [
        Case("ObserveTests.exclusiveFile") {
            try inDirectory { directory in
                let output = try ObserveOutput.reserve(directory)
                let physical = directory.hasPrefix("/var/") ? "/private" + directory : directory
                try check(output.path.hasPrefix(physical + "/") && output.path.hasSuffix(".db"), "Wrong output path.")
                let mode = try FileManager.default.attributesOfItem(atPath: output.path)[.posixPermissions] as? NSNumber
                try check(mode?.intValue == 0o600, "Capture is not private.")
                try refuse(output.path)
                for (name, target) in [("file", output.path), ("dir", directory), ("dangling", directory + "/absent")] {
                    let link = directory + "/" + name
                    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
                    try refuse(link)
                    try refuse(link + "/")
                }
                try refuse(directory + "/dir/file.db")
                try check(!FileManager.default.fileExists(atPath: directory + "/file.db"), "Followed a linked parent.")
                try refuse(directory + "/missing/file")
                try refuse(directory + "/missing/")
                try check(output.stillReserved(), "The reservation changed.")
                output.discardEmptyFile()
                try check(!FileManager.default.fileExists(atPath: output.path), "Failed startup kept an empty file.")
                let actual = try ObserveOutput.reserve(directory + "/test.db")
                try Data("keep".utf8).write(to: URL(fileURLWithPath: actual.path))
                actual.discardEmptyFile()
                try check(try String(contentsOfFile: actual.path, encoding: .utf8) == "keep", "Removed nonempty file.")
            }
        },
        Case("ObserveTests.workOutcomesAndNames") {
            let outcomes: [ObserveOutcome] = [.failed, .failed, .lostMemory, .lostCrash, .lostCrash, .failed, .failed, .failed]
            try check((UInt8(1)...8).map(ObserveOutcome.fault) == outcomes, "Unexpected worker fault mapping.")
            let exact = String(repeating: "🐑", count: 32)
            try check(ObserveRecord.label(exact + "X") == exact && ObserveRecord.label(exact) == exact,
                      "A task name did not end on the last complete UTF-8 scalar.")
        },
        Case("ObserveTests.sqliteFramesAndJoins") {
            try inDirectory { directory in
                try check(!ObserveSchema.create.contains("\""), "A schema identifier is double quoted.")
                let recording = try record(.init(detail: .full, lossless: true, destination: directory + "/'錄,音.db"))
                defer { recording.writer.stop() }
                let tick = ObserveTick(recording, window: recording.nextID())
                let turn = tick.beginTurn()
                recording.log("dbg", "hi\0世界")
                recording.specRule("limit", place: "event 4", measure: "whole-turn", most: "25.5", fix: "plans/a.md")
                recording.specRule("most-for-each", place: "growth 2", measure: "main-wake", most: "2", fix: "")
                recording.specRule("jobs", place: "", measure: "cancelled", most: "8", fix: "")
                recording.step("handles", "page", "", [1, -1, 2])
                recording.step("handles", "page", "release", [2])
                let effect = ObservedEffect(recording, id: 42, kind: 8)
                effect.record(.requested, turn: turn.id, bytes: 17)
                effect.record(.queued)
                effect.record(.started)
                let task = "X\0" + String(repeating: "a", count: 123) + "🐑"
                effect.workerJob(thread: Int64.max, task: task, queued: 1, started: 2, ended: 3,
                                 waited: true, run: 1, cpu: 4, waits: 6, tries: 7, slices: (2, 3, 9), stop: (2, 3), outcome: .lostCrash, work: AllocationCost(calls: 3, bytes: 99), memory: (8, 7, 5))
                effect.span(.roc, thread: Int64.max, start: 2, end: 3)
                effect.record(.completed, outcome: .lostCrash)
                tick.recordSync(window: 22, start: 20, end: 60, turns: 1, bytes: 17,
                                changed: 2, structure: 1, removed: 1, full: true, mount: true,
                                arrange: 5, layout: 16, paths: "ui-vstack/ui-button", views: 0, work: WorkCounters())
                let event = QueuedEvent(node: 7, handler: 42, payload: [0x41, 0x42])
                tick.finishTurn(turn, engineDone: recording.now(), event: event, handles: false, bytes: 17, layout: false,
                                totals: [32: CommandTotals(count: 1, bytes: 17)])
                let next = tick.beginTurn()
                effect.record(.delivered, turn: next.id)
                tick.finishTurn(next, engineDone: recording.now(), event: event, handles: true, bytes: 23, layout: true)
                tick.finish()
                let message = String(repeating: "🐑", count: 5000)
                recording.log("notice", message)
                recording.log("crashed", "test")
                recording.log("expect_failed", "test")
                recording.writer.record(.threads, ObserveRecord([Int64.max, 2], ["worker-8"]).bytes)
                recording.writer.record(.threads, ObserveRecord([Int64.max, 3], [""]).bytes)
                try check(recording.writer.stop() == .complete, "Recording failed.")
                // Every prepared query and insert above goes through
                // SqliteLibrary.validate, which rejects double quotes.
                let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
                for (sql, expected) in [
                    ("PRAGMA quick_check", "ok"), ("PRAGMA journal_mode", "delete"),
                    ("SELECT value FROM metadata WHERE key='schema_version'", ObserveSchema.version),
                    ("SELECT value FROM metadata WHERE key='platform'", "macos"),
                    ("SELECT value FROM metadata WHERE key='final_state'", "complete"),
                    ("SELECT value FROM metadata WHERE key='clean_shutdown'", "1"),
                    ("SELECT value FROM metadata WHERE key='pressure'", "wait"),
                    ("SELECT CAST(value AS INTEGER) > 0 FROM metadata WHERE key='process_cpu_ns'", "1"),
                    ("SELECT value FROM metadata WHERE key='detail'", "full"),
                    ("SELECT COUNT(*) FROM gaps", "0"),
                    ("SELECT most FROM spec_rules WHERE rule='limit' AND place='event 4' AND measure='whole-turn' AND fix='plans/a.md'", "25.5"),
                    ("SELECT most FROM spec_rules WHERE rule='most-for-each' AND place='growth 2' AND measure='main-wake'", "2.0"),
                    ("SELECT COUNT(*) FROM spec_rules WHERE rule='jobs' AND measure='cancelled' AND most=8", "1"),
                    ("SELECT name FROM threads WHERE exited_ns=3", "worker-8"),
                    ("SELECT COUNT(*) FROM threads WHERE name='ui'", "1"),
                    ("SELECT COUNT(*) FROM measurement_status WHERE status='unavailable'", "4"),
                    ("SELECT COUNT(*) FROM measurement_status WHERE status='complete'", "25"),
                    ("SELECT status FROM measurement_status WHERE family='audio_clicks'", "not_recorded"),
                    ("SELECT status FROM measurement_status WHERE family='findings'", "not_recorded"),
                    ("SELECT value FROM metadata WHERE key='platform_tables'", "surface_frames,audio_clicks,idle_work,request_work,spec_rules,main_thread,input_waits,size_requests,handle_samples"),
                    ("SELECT value FROM metadata WHERE key='work_counters'", WorkOp.allCases.map(\.name).joined(separator: ",")),
                    ("SELECT turns FROM ticks WHERE command_bytes=40", "2"),
                    ("SELECT command_bytes FROM syncs WHERE window_id=22 AND full_sync=1 AND changed_paths='ui-vstack/ui-button' AND arrange_ns=5 AND layout_ns=16 AND changed=2 AND structure=1 AND removed=1", "17"),
                    ("SELECT arrange_ns FROM ticks", "5"),
                    ("SELECT bytes FROM commands WHERE opcode=32 AND count=1", "17"),
                    ("SELECT COUNT(*) FROM pragma_foreign_key_list('commands') WHERE [table]='turns' AND [from]='turn_id'", "1"),
                    ("SELECT COUNT(*) FROM pragma_foreign_key_list('syncs') WHERE [table]='ticks' AND [from]='tick_id'", "1"),
                    ("SELECT COUNT(*) FROM pragma_foreign_key_list('sync_work') WHERE [table]='syncs' AND [from]='sync_id'", "1"),
                    ("SELECT COUNT(*) FROM effects WHERE kind=8 AND effect_id=42", "5"),
                    ("SELECT turn_id FROM effects WHERE event='delivered' AND outcome IS NULL", String(next.id)),
                    ("SELECT outcome FROM effects WHERE event='completed'", "lost-crash"),
                    ("SELECT length(task) FROM worker_jobs WHERE substr(task, 1, 3)='X\\0' AND outcome='lost-crash' AND wait='cpu' AND run_ns=1 AND cpu_ns=4 AND waits=6 AND stop_tries=7 AND cancel_done_ns-cancel_requested_ns=1 AND effect_id=42", "126"),
                    ("SELECT declared_bytes || '/' || peak_bytes || '/' || retained_bytes || '/' || reserved_bytes FROM worker_jobs", "8/7/5/0"),
                    ("SELECT slices || '/' || gave_way || '/' || refusals || '/' || ready_ns FROM worker_jobs", "9/2/3/9"),
                    ("SELECT alloc_bytes FROM worker_jobs WHERE alloc_calls=3 AND prepare_alloc_calls=0 AND prepare_alloc_bytes=0", "99"),
                    ("SELECT arg FROM spans WHERE span='roc-work' AND end_ns-start_ns=1", "42"),
                    ("SELECT COUNT(*) FROM turns WHERE kind='handles' AND coalesced=0", "1"),
                    ("SELECT COUNT(*) FROM turns WHERE kind='event' AND handler=42 AND coalesced=1 AND payload_bytes=2", "1"),
                    ("SELECT message FROM logs JOIN turns ON logs.turn_id=turns.id WHERE turns.node=7", "hi\\0世界"),
                    ("SELECT args FROM transitions WHERE kind='snapshot'", "1 -1 2"),
                    ("SELECT turn_id FROM transitions WHERE action='release'", String(turn.id)),
                    ("SELECT COUNT(*) FROM recorder_health WHERE id=1 AND transactions>0 AND rows_written>0", "1"),
                    ("SELECT COUNT(*) FROM (SELECT 1) AS session LEFT JOIN recorder_health AS h ON 1", "1"),
                    ("SELECT COUNT(*) FROM recorder_counters WHERE key IN ('wait_ns','peak_buffer_bytes','rows_written')", "3"),
                ] {
                    try check(try query(db, sql) == expected, "Unexpected result from \(sql).")
                }
                try check(try query(db, "PRAGMA foreign_key_check") == nil, "Orphaned recording rows.")
                let truncated = try require(try query(db, "SELECT message FROM logs WHERE kind='notice'"), "Log was lost.")
                try check(truncated.utf8.count <= 16 * 1024 && truncated.hasSuffix("... [truncated]") &&
                          !truncated.contains("\u{fffd}"), "Truncation split a UTF-8 scalar or exceeded the limit.")
            }
        },
        Case("ObserveTests.launchHasNoGapAndOneSpanForEachFirst") {
            var clock: Int64 = 0
            var spans: [String] = []
            @MainActor func work(_ time: Int64) { clock += time }
            let launch = LaunchSpans(from: -5, .process, now: { clock }) { spans.append("\($0) \($1) \($2)") }
            launch.enter(.host, at: -1)
            launch.first("ui-text") { work(1) }
            launch.enter(.mount)
            launch.first("ui-button") {
                work(2)
                // Made inside another's first, so it belongs to that one.
                launch.first("ui-text") { work(3) }
            }
            launch.first("ui-button") { work(4) }
            launch.first("ui-text") { work(5) }
            try check(!launch.end(at: clock), "The launch ended before its window was shown.")
            launch.enter(.draw)
            work(6)
            launch.first("ui-switch") { work(7) }
            try check(launch.end(at: clock), "The launch did not end with the window drawn.")
            try check(spans == ["launch-process -5 -1", "launch-host -1 1", "first-ui-button 1 6", "first-ui-text 10 15",
                                "launch-mount 1 15", "launch-draw 15 28"], "Unexpected spans \(spans).")
        },
        Case("ObserveTests.budgetFindings") {
            try inDirectory { directory in
                let session = try record(.init(detail: .summary, lossless: true, destination: directory, sentry: true))
                defer { session.writer.stop() }
                let tick = ObserveTick(session, window: 22)
                var work = WorkCounters()
                work.attrApply = 1204
                work.viewCreate = 258
                work.commandBytes = 12345
                let mount = tick.recordSync(window: 22, start: 0, end: 18_000_000, turns: 1, bytes: 30,
                                            changed: 1, structure: 0, removed: 0, full: true, mount: true,
                                            arrange: 0, layout: 0, paths: "", views: 0, work: work)
                let update = tick.recordSync(window: 22, start: 18_000_001, end: 35_000_001, turns: 1, bytes: 20,
                                             changed: 1, structure: 0, removed: 0, full: true, mount: false,
                                             arrange: 0, layout: 0, paths: "", views: 0, work: work)
                tick.finish()
                try check(session.writer.stop() == .complete, "The budget capture did not complete.")
                let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                for (sql, expected) in [
                    ("SELECT COUNT(*) FROM findings WHERE sync_id=\(mount)", "0"),
                    ("SELECT COUNT(*) FROM findings WHERE sync_id=\(update)", "2"),
                    ("SELECT COUNT(*) FROM findings WHERE kind='per-node' AND per_node=256", "2"),
                    ("SELECT rows_recorded FROM measurement_status WHERE family='findings' AND status='complete'", "2"),
                    ("SELECT COUNT(*) FROM pragma_foreign_key_list('findings') WHERE [table]='syncs' AND [from]='sync_id'", "1"),
                ] {
                    try check(try query(db, sql) == expected, "Unexpected budget result from \(sql).")
                }
                let report = try ObserveSummary(db: db).render()
                try check(report.contains("sentry        2 findings, worst sync \(update), attr-apply 1,204 (allowed 256)"),
                          "The summary did not name the worst budget finding.")
            }
        },
        Case("ObserveTests.syncWorkSurvivesWithItsSync") {
            try inDirectory { directory in
                let session = try record(.init(detail: .summary, lossless: true,
                                               destination: directory + "/work.db", sentry: true))
                defer { session.writer.stop() }
                let tick = ObserveTick(session, window: 22)
                var work = WorkCounters()
                work[.layoutPass] = 1
                let retained = tick.recordSync(window: 22, start: 15, end: 20, turns: 0, bytes: 0,
                                               changed: 0, structure: 0, removed: 0, full: true, mount: false,
                                               arrange: 0, layout: 5, paths: "", views: 0, work: work)
                work.attrApply = 1000
                // The writer drops a frame over its per-record limit even in lossless mode.
                tick.recordSync(window: 22, start: 20, end: 25, turns: 0, bytes: 0,
                                changed: 0, structure: 0, removed: 0, full: true, mount: false,
                                arrange: 0, layout: 5, paths: String(repeating: "x", count: 65536), views: 0, work: work)
                tick.finish()
                session.writer.endNodes(.init(removed: 9, kept: 2))
                session.writer.endNodes(.init(removed: 12, kept: 12)) // A second exit request keeps the first count.
                try check(session.writer.stop() == .complete, "Recording failed after dropping a sync.")
                let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                for (sql, expected) in [
                    ("SELECT COUNT(*) FROM syncs", "1"),
                    ("SELECT COUNT(*) FROM findings", "0"),
                    ("SELECT dropped FROM measurement_status WHERE family='findings' AND status='partial' AND rows_recorded=0", "1"),
                    ("SELECT sync_id FROM sync_work WHERE op='layout-pass' AND count=1", String(retained)),
                    ("SELECT group_concat(value) FROM (SELECT value FROM metadata WHERE key IN ('nodes_removed', 'nodes_kept') ORDER BY key DESC)", "9,2"),
                    ("SELECT COUNT(*) FROM sync_work", "1"),
                    ("SELECT COUNT(*) FROM measurement_status WHERE family IN ('syncs', 'sync_work') AND status='partial' AND rows_recorded=1 AND dropped=1", "2"),
                    ("SELECT COUNT(*) FROM gaps WHERE family='syncs' AND dropped=1", "1"),
                ] {
                    try check(try query(db, sql) == expected, "Unexpected result from \(sql).")
                }
                try check(try query(db, "PRAGMA foreign_key_check") == nil, "Sync work survived a dropped parent.")
            }
        },
        Case("ObserveTests.requestWorkEndsWithItsRequest") {
            try inDirectory { directory in
                let session = try record(.init(detail: .summary, lossless: true, destination: directory + "/work.db"))
                defer { session.writer.stop() }
                let requests = Requests(pending: Pending(), recordsWork: true)
                @MainActor func ask(_ id: UInt64, _ reads: Int, _ end: @MainActor (ServiceRequest) -> Void) throws {
                    requests.begin(id, kind: 13, handler: nil, allowsUpdates: false) {
                        EffectObservation(session, id: id, kind: 13, request: $0)
                    }
                    let flight = try require(requests[id], "The request did not start.")
                    for _ in 0..<reads { flight.work?.count(.fileRead) }
                    flight.work?.count(.fileReadBytes, by: reads * 10)
                    end(flight.request)
                }
                let payload = Wire.serviceAnswer(tag: 18, [], handleCount: 0, last: true)
                try ask(5, 3) {
                    requests.answered($0, .last(.ok), bytes: payload.count)
                    requests.finish($0)
                }
                try ask(6, 2) { _ in requests.cancel(6, cancelHeld: { _ in false }, drop: { _ in }) }
                try ask(7, 0) {
                    requests.answered($0, .last(.ok), bytes: payload.count)
                    requests.finish($0)
                }
                // What outlives the request has a row of its own, once nobody
                // works for it any more. So has the state a job prepared.
                requests.begin(8, kind: 8, handler: nil, allowsUpdates: false) {
                    EffectObservation(session, id: 8, kind: 8, request: $0)
                }
                var late = requests[8]?.work
                late?.setPreparing(true)
                late?.count(.fileRead, by: 4)
                late?.count(.mainWake)
                late?.setPreparing(false)
                requests.cancel(8, cancelHeld: { _ in false }, drop: { _ in })
                late?.count(.fileRead, by: 8)
                late = nil
                try ask(9, 1) { _ in requests.teardown() }
                try check(session.writer.stop() == .complete, "Recording failed.")
                let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                let rows = try db.prepare("""
                    SELECT e.effect_id || ' ' || e.event || ' ' || w.part || ' ' || w.op || ' ' || w.count
                    FROM request_work AS w JOIN effects AS e ON e.request = w.request AND e.outcome IS NOT NULL
                    ORDER BY e.id, w.part, w.op
                    """)
                for expected in ["5 completed request file-read 3", "5 completed request file-read-bytes 30",
                                 "6 cancelled request file-read 2", "6 cancelled request file-read-bytes 20",
                                 "8 cancelled after-end file-read 8", "8 cancelled prepare file-read 4",
                                 "8 cancelled request main-wake 1",
                                 "9 cancelled request file-read 1", "9 cancelled request file-read-bytes 10"] {
                    try check(try rows.step() && rows.text(0) == expected, "Expected \(expected).")
                }
                try check(try !rows.step(), "A request that did nothing has counts, or kept those of an earlier use of its id.")
                try check(try query(db, "SELECT COUNT(DISTINCT request) FROM effects") == "5", "Two uses of one id share a request.")
                try check(try query(db, "SELECT status || rows_recorded FROM measurement_status WHERE family='request_work'") == "complete9",
                          "The counts have no status.")
            }
        },
        Case("ObserveTests.droppedRequestWorkIsReported") {
            try inDirectory { directory in
                let output = try ObserveOutput.reserve(directory)
                let database = try ObserveDatabase(output: output, options: .init(), ui: 1,
                                                   origin: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
                var work = WorkCounters()
                work.fileRead = 7
                work.mainWake = 2
                let buffer = ObserveBuffer(capacity: 128)
                for (key, expected) in [(1, ObserveBuffer.Append.appended), (2, .dropped)] as [(Int64, ObserveBuffer.Append)] {
                    var row = ObserveRecord([9, 20 + key, key], ["request"])
                    row.put(work)
                    try check(row.bytes.withUnsafeBytes { buffer.append(.requestWork, $0, wait: false) } == expected,
                              "The counts of request \(key) should be \(expected).")
                }
                _ = try database.write(buffer.swapBatch())
                buffer.didCommit()
                buffer.stop(crashed: false)
                try database.finish(buffer.seal())
                let db = try SqliteLibrary(path: output.path, flags: SqliteLibrary.reader)
                try check(try query(db, "SELECT group_concat(request || ' ' || op || ' ' || count) FROM request_work") == "1 file-read 7,1 main-wake 2",
                          "The counts of the two requests are wrong.")
                try check(try query(db, "SELECT status || dropped FROM measurement_status WHERE family='request_work'") == "partial1",
                          "The status hides the dropped counts.")
            }
        },
        Case("ObserveTests.aJobThatNeverEndsHasStarted") {
            try inDirectory { directory in
                let session = try record(.init(detail: .summary, lossless: true, destination: directory + "/work.db"))
                defer { session.writer.stop() }
                let effect = EffectObservation(session, id: 1, kind: 13)
                effect.step(.startWork)
                let began = DispatchSemaphore(value: 0)
                Thread {
                    _ = effect.begin()
                    began.signal()
                }.start()
                began.wait()
                session.writer.stop()
                let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                try check(try query(db, "SELECT group_concat(event) FROM (SELECT event FROM effects ORDER BY id)") == "requested,queued,started",
                          "The recording does not show what was running.")
                try check(try query(db, "SELECT COUNT(*) FROM effects WHERE event='started' AND thread_id=(SELECT id FROM threads WHERE role='ui')") == "0",
                          "The main thread said that the job started.")
            }
        },
        Case("ObserveTests.handleTableDetail") {
            try inDirectory { directory in
                for (detail, snapshots, steps) in [
                    (Settings.Observation.Detail.summary, "0", "0"),
                    (.standard, "1", "1"),
                    (.full, "1", "1"),
                ] {
                    let recording = try record(.init(detail: detail, lossless: true,
                                                     destination: directory + "/\(detail.rawValue).db"))
                    defer { recording.writer.stop() }
                    let table = HandleTable(record: recording.handleTable("page"))
                    let file = FileEntry(testSize: 1, name: "example.txt", mime: "text/plain")
                    _ = try require(table.mint(file, as: .file), "Could not mint a handle.")
                    try check(recording.writer.stop() == .complete, "Recording failed.")
                    let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
                    try check(try query(db, "SELECT COUNT(*) FROM transitions WHERE model='handle_table' AND kind='snapshot'") == snapshots,
                              "Wrong handle-table snapshot count for \(detail).")
                    try check(try query(db, "SELECT COUNT(*) FROM transitions WHERE model='handle_table' AND kind='step' AND action='mint'") == steps,
                              "Wrong handle-table mint count for \(detail).")
                    table.discard()
                }
            }
        },
        Case("ObserveTests.paintTickBeforeClose") {
            try inDirectory { directory in
                let session = try record(.init(lossless: true, destination: directory))
                defer { session.writer.stop() }
                session.writer.noteAudioTiming()
                let tick = ObserveTick(session, window: 1)
                tick.paint = true
                let turn = tick.beginTurn()
                tick.finishTurn(turn, engineDone: session.now(), event: nil, handles: false, bytes: 0, layout: true)
                session.surfaceFrame(id: session.nextID(), tick: tick.id, tickStart: tick.start, window: tick.window, surface: 71,
                                     label: "test", metal: true, refresh: 1, target: 2, drawnFor: 2, draw: 1,
                                     presented: nil, gpu: nil, skipped: false)
                // A nested turn inserted the provisional parent, then the
                // frame arrived without the closing tick.
                try check(session.writer.stop() == .complete, "Writer failed before closing the paint.")
                let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                try check(try query(db, "SELECT kind FROM ticks WHERE end_ns=start_ns AND paint_ns=0") == "paint",
                          "A provisional paint tick was misclassified as a delivery.")
                try check(try query(db, "SELECT status FROM measurement_status WHERE family='audio_clicks' AND rows_recorded=0") == "complete",
                          "An enabled detector with no clicks was reported as disabled.")
            }
        },
        Case("ObserveTests.paintFramesAndLabels") {
            try inDirectory { directory in
                for detail in [Settings.Observation.Detail.summary, .standard, .full] {
                    let recorded = detail != .summary
                    let session = try record(.init(detail: detail, lossless: true,
                                                   destination: directory + "/\(detail.rawValue).db"))
                    defer { session.writer.stop() }
                    let tick = ObserveTick(session, window: 20)
                    tick.paint = true
                    let label = "a\0" + String(repeating: "b", count: 124) + "🐑"
                    session.surfaceFrame(id: session.nextID(), tick: tick.id, tickStart: tick.start, window: tick.window, surface: 71,
                                         label: label, metal: false, refresh: 100, target: 110,
                                         drawnFor: 110, draw: 40, presented: nil, gpu: nil, skipped: false)
                    session.audioClick(heard: 1, latency: 0.04)
                    tick.finish()
                    try check(session.writer.stop() == .complete, "Unable to finish \(detail) paint capture.")
                    let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                    let expected = recorded ? "complete" : "not_recorded"
                    for (sql, value) in [
                        ("SELECT COUNT(*) FROM ticks WHERE kind='paint' AND paint_ns=end_ns-start_ns AND paint_ns>0", "1"),
                        ("SELECT rows_recorded FROM measurement_status WHERE family='paint' AND status='complete'", "1"),
                        ("SELECT COUNT(*) FROM measurement_status WHERE family IN ('surface_frames','audio_clicks') AND status='\(expected)'", "2"),
                        ("SELECT COUNT(*) FROM surface_frames", recorded ? "1" : "0"),
                        ("SELECT COUNT(*) FROM audio_clicks WHERE latency_ns=40000000", recorded ? "1" : "0"),
                    ] {
                        try check(try query(db, sql) == value, "Unexpected \(detail) result from \(sql).")
                    }
                    if recorded {
                        let stored = try query(db, "SELECT surface FROM surface_frames WHERE surface_id=71 AND gpu_ns IS NULL AND presented_ns IS NULL")
                        try check(stored == "a\\0" + String(repeating: "b", count: 124), "Frame label split a scalar or lost its suffix.")
                    }
                    try check(try query(db, "PRAGMA foreign_key_check") == nil, "Frame lost its paint tick.")
                }
            }
        },
        Case("ObserveTests.classifyTurns") {
            let node = Wire.effectNode
            try check(ObserveTick.kind(nil, handles: false) == "mount", "Mount.")
            for (tag, kind) in [(UInt8(254), "private"), (255, "opportunity"), (0, "effect-answer")] {
                let event = QueuedEvent(node: node, handler: 0, payload: [tag])
                try check(ObserveTick.kind(event, handles: false) == kind, "Wrong turn kind for \(tag).")
            }
            let answer = QueuedEvent(node: node, handler: 0, payload: [254],
                                     service: ServiceDelivery(request: ServiceRequest(id: 3), .last(.ok), handles: [], timer: false))
            try check(ObserveTick.kind(answer, handles: false) == "effect-answer", "Misclassified service answer.")
            try check(ObserveTick.kind(answer, handles: true) == "handles", "Missed worker handles.")
        },
        Case("ObserveTests.droppedAndCrashed") {
            try inDirectory { directory in
                let session = try record(.init(detail: .summary, destination: directory))
                session.step("handles", "page", "take", [1])
                session.writer.record(.logs, [UInt8](repeating: 0, count: 65536))
                session.log("notice", "last")
                try check(session.writer.stop(crashed: true) == .appCrashed, "Crash was lost.")
                let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                try check(try query(db, "SELECT value FROM metadata WHERE key='final_state'") == "app_crashed", "Crash state.")
                try check(try query(db, "SELECT value FROM metadata WHERE key='clean_shutdown'") == "0", "Crash marked clean.")
                try check(try query(db, "SELECT dropped FROM gaps WHERE family='logs' AND seq_start=1") == "1", "Gap missing.")
                try check(try query(db, "SELECT status FROM measurement_status WHERE family='transitions'") == "not_recorded",
                          "Summary enabled transitions.")
                try check(try query(db, "SELECT COUNT(*) FROM transitions") == "0", "Unexpected transitions.")
            }
        },
        Case("ObserveTests.retryGapAfterSqliteFailure") {
            try inDirectory { directory in
                let output = try ObserveOutput.reserve(directory)
                let database = try ObserveDatabase(output: output, options: .init(), ui: 1,
                                                   origin: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
                let db = try SqliteLibrary(path: output.path, flags: SqliteLibrary.capture)
                // Fail the gap step in a data transaction. The same INSERT
                // can succeed after rollback, when the log no longer exists.
                try db.execute("""
                    CREATE TRIGGER reject_batch BEFORE INSERT ON gaps WHEN EXISTS (SELECT 1 FROM logs)
                    BEGIN SELECT RAISE(ROLLBACK, 'test gap failure'); END;
                    """)
                let buffer = ObserveBuffer(capacity: 4096)
                let log = ObserveRecord([9, 20, 1, 0], ["dbg", "discard"]).bytes
                try check(log.withUnsafeBytes { buffer.append(.logs, $0, wait: false) } == .appended, "Missing log.")
                let large = [UInt8](repeating: 0, count: 65536)
                try check(large.withUnsafeBytes { buffer.append(.logs, $0, wait: false) } == .dropped, "Missing gap.")
                do {
                    _ = try database.write(buffer.swapBatch())
                    try check(false, "The trigger did not roll back the data transaction.")
                } catch let error as SqliteLibrary.Failure {
                    try check(error.description.contains("test gap failure"), "Unexpected database error.")
                    buffer.fail()
                    try database.finish(buffer.seal())
                }
                try check(try query(db, "SELECT COUNT(*) FROM logs") == "0", "The failed transaction wrote a log.")
                try check(try query(db, "SELECT SUM(dropped) FROM gaps WHERE family='logs'") == "2", "Missing retry gaps.")
                try check(try query(db, "SELECT value FROM metadata WHERE key='final_state'") == "recorder_failed",
                          "The recorder never reported the failed transaction.")
            }
        },
        Case("ObserveTests.failedBatchRollsBackCounts") {
            try inDirectory { directory in
                let output = try ObserveOutput.reserve(directory)
                let database = try ObserveDatabase(output: output, options: .init(), ui: 1,
                                                   origin: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
                let buffer = ObserveBuffer(capacity: 4096)
                for payload in [ObserveRecord([9, 20, 1, 0], ["dbg", "discard"]).bytes, [0]] {
                    let accepted = payload.withUnsafeBytes { buffer.append(.logs, $0, wait: false) }
                    try check(accepted == .appended, "Unexpected drop in test batch.")
                }
                do {
                    _ = try database.write(buffer.swapBatch())
                    try check(false, "A malformed frame committed.")
                } catch is ObserveRecord.Malformed {
                    buffer.fail()
                    try database.finish(buffer.seal())
                }
                let db = try SqliteLibrary(path: output.path, flags: SqliteLibrary.reader)
                try check(try query(db, "SELECT COUNT(*) FROM logs") == "0", "Partial log transaction committed.")
                try check(try query(db, "SELECT dropped FROM gaps WHERE family='logs' AND seq_start=1 AND seq_end=2") == "2",
                          "The failed batch left no gap.")
                try check(try query(db, "SELECT value FROM metadata WHERE key='final_state'") == "recorder_failed",
                          "Could not persist failure.")
                try check(try query(db, "SELECT rows_recorded FROM measurement_status WHERE family='logs' AND dropped=2") == "0",
                          "A rolled-back log was counted.")
                try check(try query(db, "SELECT rows_recorded FROM measurement_status WHERE family='threads'") == "1",
                          "A rolled-back thread was counted.")
            }
        },
        Case("ObserveTests.maxMiB") {
            try inDirectory { directory in
                for lossless in [false, true] {
                    let session = try record(.init(lossless: lossless, maxMiB: 1, destination: directory + "/\(lossless).db"))
                    let long = String(repeating: "x", count: 16384)
                    for _ in 0..<80 { session.log("dbg", long) }
                    try check(session.writer.stop() == .outputLimit, "Output limit was ignored.")
                    let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                    try check(try query(db, "SELECT value FROM metadata WHERE key='final_state'") == "output_limit", "Limit state.")
                    try check(try query(db, "PRAGMA quick_check") == "ok", "Invalid database after a limit.")
                }
            }
        },
    ]
}

extension Observe {
    /// Makes this the app's recording while `test` runs.
    @MainActor func withTestRecording(_ test: () throws -> Void) rethrows {
        let previous = Self.current
        Self.install(self)
        defer { Self.install(previous) }
        try test()
    }
}
