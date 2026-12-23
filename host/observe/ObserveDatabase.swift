import Foundation
import HostCore

/// The writer thread owns this object, its connection and all the statements.
/// SQLite never sees a pointer into the producer's active buffer.
final class ObserveDatabase: ObserveSink {
    private let db: SqliteLibrary
    private let options: Settings.Observation
    private let ui: Int64
    private let origin: UInt64
    private var statements: [String: SqliteLibrary.Statement] = [:]
    private var threads: [Int64: Bool] = [:] // whether the real name is known
    private var measured = [Int64](repeating: 0, count: ObserveFamily.allCases.count)
    private var missedThreadReads: Int64 = 0
    private var activeNs: Int64 = 0
    private var outputBytes: Int64 = 0
    private var deferringCompletion = false
    private var outputLimit: Int64 { options.maxMiB << 20 }

    private static let inputReason = "Painted timing is the main run loop's pre-sleep boundary. Display presentation is unknown."

    private static let unavailable = ["messages", "worker_slices", "worker_budget", "native_calls"]
    private static let specStepDetails = ["spec_step_work", "spec_step_spans"]

    init(output: ObserveOutput, options: Settings.Observation, ui: Int64, origin: UInt64, poison: Bool = false, forcedDisplay: Bool = false) throws {
        self.options = options
        self.ui = ui
        self.origin = origin
        guard output.stillReserved() else { throw ObserveOutput.Failure(message: "The observatory capture path changed before it opened.") }
        db = try SqliteLibrary(path: output.path, flags: SqliteLibrary.capture)
        guard output.stillReserved() else { throw ObserveOutput.Failure(message: "The observatory capture path changed while opening it.") }
        try db.enableWAL()
        try db.execute("PRAGMA synchronous = NORMAL; PRAGMA busy_timeout = 250; PRAGMA checkpoint_fullfsync = OFF; PRAGMA foreign_keys = ON;")
        try transaction {
            try db.execute(ObserveSchema.create)
            for (key, value) in [
                ("schema_version", ObserveSchema.version), ("platform", "macos"), ("pressure", options.lossless ? "wait" : "drop"),
                ("platform_tables", "surface_frames,audio_clicks,idle_work,request_work,spec_rules,main_thread,input_waits,size_requests,handle_samples"),
                ("work_counters", WorkOp.allCases.map(\.name).joined(separator: ",")),
                ("detail", options.detail.rawValue), ("sqlite_version", SqliteLibrary.version),
                ("clock_source", "clock_gettime_nsec_np(CLOCK_UPTIME_RAW)"), ("clock_origin_ns", String(origin)),
                ("clean_shutdown", "0"),
                ("final_state", "recording"), ("stopped_seq", "0"), ("capture_path", output.path),
                ("executable", Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""),
            ] { try metadata(key, value) }
            if poison { try metadata("poison", "1") }
            if forcedDisplay { try metadata("forced_display", "1") }
            try metadata("alloc_sample_rate", String(options.sampleRate))
            try metadata("alloc_sample_always_bytes", String(ObserveAllocationSampler.alwaysBytes))
            if options.detail == .full { try metadata("deferred_indexes", "pending") }
            try addThread(ui, at: 0, name: "ui", role: "ui")
            for family in Self.unavailable {
                try status(family, "unavailable", "This family is unavailable on macOS.")
            }
            try status("paint", "partial", "Recording is in progress.", detail: "summary")
            try status("sync_work", "partial", "Recording is in progress.", detail: "summary")
            if options.sentry {
                try status("findings", "partial", "Recording is in progress.", detail: "summary")
            } else {
                try status("findings", "not_recorded", "Enable sentry to judge layout passes.", detail: "summary")
            }
            try status("thread_samples", "partial", "Recording is in progress.", detail: "summary")
            for table in Self.specStepDetails {
                try status(table, "partial", "Recording is in progress.", detail: "summary")
            }
            for family in ObserveFamily.allCases {
                if required(family) == "full", options.detail != .full {
                    try status(family.name, "not_recorded", "\(family.name) requires full detail.", detail: "full")
                } else if required(family) == "standard", options.detail == .summary {
                    try status(family.name, "not_recorded", "\(family.name) requires standard detail.", detail: "standard")
                } else {
                    try status(family.name, "partial", "Recording is in progress.", detail: required(family))
                }
            }
        }
    }

    private func required(_ family: ObserveFamily) -> String {
        switch family {
        case .transitions, .surfaceFrames, .audioClicks, .input: "standard"
        case .commands, .allocations: "full"
        default: "summary"
        }
    }

    private func transaction(_ body: () throws -> Void) throws {
        // The writer can still close a failed capture if a later
        // transaction succeeds. Its totals must describe committed rows.
        let previousThreads = threads
        let previousCounts = measured
        let previousMisses = missedThreadReads
        let previousBytes = outputBytes
        try db.execute("BEGIN")
        do {
            try body()
            try db.execute("COMMIT")
        } catch {
            // A failed sqlite3_step leaves its statement unbindable until
            // reset or finalized. Recovery may immediately retry a gap
            // INSERT, including after SQLite rolled the batch back itself.
            statements.removeAll()
            try? db.execute("ROLLBACK")
            threads = previousThreads
            measured = previousCounts
            missedThreadReads = previousMisses
            outputBytes = previousBytes
            throw error
        }
    }

    private func statement(_ sql: String) throws -> SqliteLibrary.Statement {
        if let cached = statements[sql] { return cached }
        let prepared = try db.prepare(sql)
        statements[sql] = prepared
        return prepared
    }

    /// Parameters are numbered in binding order. Inputs never become SQL.
    private func insert(_ sql: String, _ numbers: [Int64] = [], _ strings: [String] = []) throws {
        let row = try statement(sql)
        var at: Int32 = 1
        for number in numbers {
            try row.bind(number, at: at)
            at += 1
        }
        for text in strings {
            try row.bind(text, at: at)
            at += 1
        }
        _ = try row.step()
        try row.reset()
    }

    private func scalar(_ sql: String) throws -> Int64 {
        let query = try statement(sql)
        guard try query.step(), let value = query.integer(0) else { throw ObserveRecord.Malformed() }
        try query.reset()
        return value
    }

    private func fileBytes() throws -> Int64 {
        try scalar("PRAGMA page_count") * scalar("PRAGMA page_size")
    }

    private func metadata(_ key: String, _ value: String) throws {
        try insert("INSERT OR REPLACE INTO metadata(key,value) VALUES(?1,?2)", [], [key, value])
    }

    private func status(_ family: String, _ status: String, _ reason: String,
                        detail: String = "standard", dropped: Int64 = 0, rows: Int64 = 0) throws {
        try insert("""
            INSERT OR REPLACE INTO measurement_status(family,status,dropped,reason,required_detail,rows_recorded,omitted_events)
            VALUES(?3,?4,?1,?5,?6,?2,?1)
            """, [dropped, rows], [family, status, reason, detail])
    }

    private func addThread(_ id: Int64, at: Int64, name: String, role: String, named: Bool = true) throws {
        if let known = threads[id], known || !named { return }
        try insert("""
            INSERT INTO threads(id,name,role,started_ns,os_tid,first_ns) VALUES(?1,?3,?4,?2,?1,?2)
            ON CONFLICT(id) DO UPDATE SET name=excluded.name,role=excluded.role,
                started_ns=excluded.started_ns,first_ns=excluded.first_ns
            """, [id, at], [name, role])
        threads[id] = named
    }

    private func writeSample(_ sample: ObserveSample, id: Int64) throws {
        try insert("""
            INSERT INTO samples(id,ts_ns,working_set,private_bytes,roc_live_bytes,roc_peak_bytes,
                recorder_bytes,recorder_backlog_bytes,effects_queued,workers_running,threads_live,
                threads_os,wakeups,fds_open,gdi_handles,user_handles,raster_backlog,storage_queued)
            VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,0,0,0,0)
            """, [id, sample.threads.at, sample.workingSet, sample.footprint, sample.gauges.rocLive,
                  sample.gauges.rocPeak, sample.recorderBytes, sample.backlog, sample.gauges.effects,
                  sample.gauges.workers, Int64(sample.threads.live),
                  sample.systemThreads, sample.wakeups, sample.openFiles])
        for (kind, open) in sample.handles where open > 0 {
            try insert("INSERT INTO handle_samples(sample_id,kind,open) VALUES(?1,?3,?2)", [id, Int64(open)], [kind.name])
        }
        for cpu in sample.threads.cpu {
            let thread = cpu.thread
            try addThread(thread.id, at: thread.started, name: thread.name, role: thread.id == ui ? "ui" : "worker")
            try insert("""
                INSERT INTO thread_samples(sample_id,thread_id,user_ns,kernel_ns) VALUES(?1,?2,?3,?4)
                """, [id, thread.id, cpu.user, cpu.system])
        }
        missedThreadReads += Int64(sample.threads.live - sample.threads.cpu.count)
        measured[Int(ObserveFamily.samples.rawValue)] += 1
    }

    func write(_ batch: ObserveBatch) throws -> Bool {
        let start = HostClock.now()
        try transaction {
            for (offset, sample) in batch.samples.enumerated() {
                try writeSample(sample, id: batch.firstSampleID + Int64(offset))
            }
            for exit in batch.exits {
                let thread = exit.thread
                try addThread(thread.id, at: thread.started, name: thread.name, role: thread.id == ui ? "ui" : "worker")
                try retireThread(thread.id, at: exit.at)
            }
            try batch.forEachRecord { family, seq, bytes in
                var record = ObserveRecord.Cursor(bytes: bytes)
                try writeRow(family, seq, &record)
                guard record.done else { throw ObserveRecord.Malformed() }
                measured[Int(family.rawValue)] += 1
            }
            try insertGaps(batch.gaps)
            // The sink may throw only before committing a batch.
            outputBytes = try fileBytes()
        }
        activeNs += Int64(HostClock.now() - start)
        return outputBytes > outputLimit
    }

    private func insertGaps(_ gaps: [ObserveGap]) throws {
        for gap in gaps {
            try insert("""
                INSERT INTO gaps(seq_start,seq_end,family,dropped,id,thread_id,lost)
                VALUES(?1,?2,?5,?3,?1,?4,?3)
                """, [gap.first, gap.last, gap.count, gap.thread], [gap.family.name])
        }
    }

    private func retireThread(_ id: Int64, at: Int64) throws {
        try insert("UPDATE threads SET exited_ns=?1 WHERE id=?2 AND exited_ns IS NULL", [at, id])
    }

    // A swap may separate a pass or a turn from the end of its tick.
    // Keep the parent even if the process exits or drops the closing row.
    private func ensureTick(_ tick: Int64, _ thread: Int64, _ window: Int64, _ tickStart: Int64, paint: Bool = false) throws {
        let tickKind = paint ? "paint" : window == 0 ? "other" : "deliver"
        try insert("""
            INSERT OR IGNORE INTO ticks(id,thread_id,window_id,kind,start_ns,end_ns,turn_ns,apply_ns,
                sync_ns,layout_ns,paint_ns,effects_started,effects_completed,alloc_bytes,alloc_calls,
                free_calls,live_bytes,peak_live_bytes,turns,command_bytes)
            VALUES(?1,?2,?3,?5,?4,?4,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
            """, [tick, thread, window, tickStart], [tickKind])
        // A nested turn or sync can have inserted the placeholder first.
        // Preserve its identity even if the closing paint tick is dropped.
        if paint {
            try insert("UPDATE ticks SET kind='paint' WHERE id=?1 AND end_ns=start_ns AND kind<>'paint'", [tick])
        }
    }

    private func writeRow(_ family: ObserveFamily, _ seq: Int64, _ record: inout ObserveRecord.Cursor) throws {
        let thread = try record.integer()
        let at = try record.integer()
        // A start notification can itself be lost under pressure. Preserve
        // the foreign key of the first surviving record on that thread.
        if threads[thread] == nil, family != .threads {
            try addThread(thread, at: at, name: "thread-\(thread)", role: "worker", named: false)
        }
        switch family {
        case .samples: throw ObserveRecord.Malformed() // samples bypass producer frames
        case .threads:
            let name = try record.text()
            if name.isEmpty {
                try addThread(thread, at: at, name: "thread-\(thread)", role: "worker", named: false)
                try retireThread(thread, at: at)
            } else {
                try addThread(thread, at: at, name: name, role: "worker")
            }
        case .ticks:
            // The tick is complete only after every turn has returned.
            var numbers = [thread, at]
            for _ in 0..<23 { numbers.append(try record.integer()) }
            try insert("""
                INSERT OR REPLACE INTO ticks(id,thread_id,window_id,kind,start_ns,end_ns,turn_ns,apply_ns,
                    sync_ns,layout_ns,paint_ns,effects_started,effects_completed,alloc_bytes,alloc_calls,
                    free_calls,live_bytes,peak_live_bytes,turns,command_bytes,arrange_ns,forced_display_ns,run_loop_id,suspended_ns,
                    cpu_ns,suspended_cpu_ns,dispatched)
                VALUES(?3,?1,?4,?26,?2,?5,?6,?7,?8,?9,CASE WHEN ?26='paint' THEN ?5-?2 ELSE 0 END,
                       ?10,?11,?14,?15,?16,?17,?18,?12,?13,?19,?20,?21,?22,?23,?24,?25)
                """, numbers, [try record.text()])
        case .turns:
            let tick = try record.integer()
            let window = try record.integer()
            let tickStart = try record.integer()
            try ensureTick(tick, thread, window, tickStart)
            var numbers = [thread, at, tick]
            for _ in 0..<17 { numbers.append(try record.integer()) }
            try insert("""
                INSERT INTO turns(id,tick_id,thread_id,kind,node,handler,start_ns,end_ns,engine_ns,apply_ns,
                    payload_bytes,command_bytes,coalesced,alloc_bytes,alloc_calls,answers,cpu_ns,engine_cpu_ns,effects_started,effects_start_ns,readers_tested,effect_id)
                VALUES(?4,?3,?1,?21,?5,?6,?2,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,?18,?19,?20,CASE WHEN ?15>0 THEN ?6 ELSE 0 END)
                """, numbers, [try record.text()])
        case .syncs:
            var numbers = [thread, at]
            for _ in 0..<13 { numbers.append(try record.integer()) }
            let tickStart = try record.integer()
            try ensureTick(numbers[3], thread, record.integer(), tickStart)
            let views = try record.integer()
            try insert("""
                INSERT INTO syncs(thread_id,start_ns,id,tick_id,window_id,end_ns,turns,command_bytes,
                    changed,structure,removed,full_sync,is_mount,arrange_ns,layout_ns,paint_ns,changed_paths)
                VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,0,?16)
                """, numbers, [try record.text()])
            var work = WorkCounters()
            while !record.done {
                let (op, count) = try record.work()
                try insert("INSERT INTO sync_work(sync_id,op,count) VALUES(?1,?3,?2)", [numbers[2], count], [op.name])
                if options.sentry { work[op] = count }
            }
            if options.sentry {
                // Derive every finding from the same committed facts as the
                // live check. A sync, its work and all findings share a fate.
                let findings = WorkBudget.judge(work, changed: numbers[8], removed: numbers[10], views: views,
                                                mount: numbers[12] != 0)
                for finding in findings {
                    try insert("INSERT INTO findings(sync_id,kind,op,value,per_node) VALUES(?1,?4,?5,?2,?3)",
                               [numbers[2], finding.value, finding.allowance], ["per-node", finding.op.name])
                }
            }
        case .idleWork:
            try insert("INSERT INTO idle_work(thread_id,end_ns,id,window_id,count,op) VALUES(?1,?2,?3,?4,?5,?6)",
                       [thread, at, record.integer(), record.integer(), record.integer()], [record.text()])
        case .sizeRequests:
            let numbers = [thread, at, try record.integer(), try record.integer(), try record.integer(), try record.integer()]
            try insert("INSERT INTO size_requests(thread_id,end_ns,id,window_id,sync_id,count,path,view) VALUES(?1,?2,?3,?4,NULLIF(?5,0),?6,?7,?8)",
                       numbers, [try record.text(), try record.text()])
        case .mainThread:
            let id = try record.integer()
            var numbers = [id, at]
            for _ in 0..<4 { numbers.append(try record.integer()) }
            let kind = ObserveTick.TurnKind(rawValue: UInt8(clamping: try record.integer()))?.name ?? ""
            for _ in 0..<8 { numbers.append(try record.integer()) }
            try insert("""
                INSERT INTO main_thread(id,start_ns,end_ns,wait_ns,tick_id,turn_id,working_ns,own_threads_ns,engine_own_threads_ns,
                    waiting_ns,engine_waiting_ns,recorder_ns,suspended_ns,unseen_ns,turn_kind)
                VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15)
                """, numbers, [kind])
        case .inputWaits:
            try insert("INSERT INTO input_waits(id,start_ns,end_ns,cpu_ns) VALUES(?1,?2,?3,?4)",
                       [try record.integer(), at, try record.integer(), try record.integer()])
        case .specRules:
            try insert("INSERT INTO spec_rules(id,rule,place,measure,most,fix) VALUES(?1,?2,?3,?4,CAST(?5 AS REAL),?6)",
                       [try record.integer()], [try record.text(), try record.text(), try record.text(), try record.text(), try record.text()])
        case .specSteps:
            let id = try record.integer()
            let line = try record.integer()
            let column = try record.integer()
            let end = try record.integer()
            let peak = try record.integer()
            let engine = try record.integer()
            let apply = try record.integer()
            let layout = try record.integer()
            try insert("""
                INSERT INTO spec_steps(id,line,col,start_ns,end_ns,peak_rss_bytes,spec_file,test_name,step_text,expectation)
                VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)
                """, [id, line, column, at, end, peak],
                [try record.text(), try record.text(), try record.text(), try record.text()])
            for (phase, duration) in [("engine", engine), ("apply", apply), ("layout", layout)] {
                try insert("INSERT INTO spec_step_spans(step_id,duration_ns,phase) VALUES(?1,?2,?3)", [id, duration], [phase])
            }
            while !record.done {
                let (op, count) = try record.work()
                try insert("INSERT INTO spec_step_work(step_id,count,op) VALUES(?1,?2,?3)", [id, count], [op.name])
            }
        case .commands:
            let turn = try record.integer()
            let opcode = try record.integer()
            let count = try record.integer()
            let bytes = try record.integer()
            try insert("INSERT INTO commands(turn_id,opcode,count,bytes) VALUES(?1,?2,?3,?4)",
                       [turn, opcode, count, bytes])
        case .allocations:
            var numbers = [seq, thread, at]
            for _ in 0..<8 { numbers.append(try record.integer()) }
            try insert("""
                INSERT INTO allocations(id,thread_id,at_ns,turn_id,kind,address,prior_address,bytes,prior_bytes,weight,prior_weight)
                VALUES(?1,?2,?3,?4,CASE ?5 WHEN 0 THEN 'alloc' WHEN 1 THEN 'realloc' WHEN 2 THEN 'free' END,
                       ?6,NULLIF(?7,0),?8,NULLIF(?9,-1),?10,?11)
                """, numbers)
        case .effects:
            var numbers = [thread, at]
            for _ in 0..<6 { numbers.append(try record.integer()) }
            try insert("""
                INSERT INTO effects(thread_id,ts_ns,id,effect_id,kind,turn_id,bytes,request,event,outcome)
                VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,NULLIF(?10,''))
                """, numbers, [try record.text(), try record.text()])
        case .requestWork:
            let request = try record.integer()
            let part = try record.text()
            while !record.done {
                let (op, count) = try record.work()
                try insert("INSERT INTO request_work(request,count,part,op) VALUES(?1,?2,?3,?4) ON CONFLICT DO UPDATE SET count = count + excluded.count", [request, count], [part, op.name])
            }
        case .surfaceFrames:
            let window = try record.integer()
            let id = try record.integer()
            let tick = try record.integer()
            try ensureTick(tick, thread, window, at, paint: true)
            var numbers = [id, tick]
            for _ in 0..<8 { numbers.append(try record.integer()) }
            // Real clock stamps can precede the capture origin. Only the
            // reserved minimum value denotes a missing callback.
            try insert("""
                INSERT INTO surface_frames(id,tick_id,surface_id,surface,renderer,refresh_ns,target_ns,drawn_for_ns,
                    draw_ns,presented_ns,gpu_ns,skipped)
                VALUES(?1,?2,?10,?11,?12,?3,?4,?5,?6,NULLIF(?7,-9223372036854775808),NULLIF(?8,-9223372036854775808),?9)
                """, numbers, [try record.text(), try record.text()])
        case .audioClicks:
            try insert("INSERT INTO audio_clicks(id,heard_ns,latency_ns) VALUES(?1,?2,?3)",
                       [try record.integer(), at, try record.integer()])
        case .input:
            var numbers = [at]
            for _ in 0..<9 { numbers.append(try record.integer()) }
            try insert("""
                INSERT INTO input(id,window_id,msg,os_time_ms,received_ns,turn_id,turn_end_ns,sync_id,sync_end_ns,painted_ns)
                VALUES(?2,?3,?4,NULLIF(?5,-9223372036854775808),?1,
                       NULLIF(?6,-9223372036854775808),NULLIF(?7,-9223372036854775808),
                       NULLIF(?8,-9223372036854775808),NULLIF(?9,-9223372036854775808),NULLIF(?10,-9223372036854775808))
                """, numbers)
        case .spans:
            let id = try record.integer()
            let effect = try record.integer()
            let end = try record.integer()
            try insert("""
                INSERT INTO spans(thread_id,start_ns,id,arg,end_ns,span,depth) VALUES(?1,?2,?3,?4,?5,?6,0)
                """, [thread, at, id, effect, end], [try record.text()])
        case .workerJobs:
            var numbers = [thread, at]
            for _ in 0..<20 { numbers.append(try record.integer()) }
            // The remaining fields belong to the Windows runtime's scheduler.
            try insert("""
                INSERT INTO worker_jobs(thread_id,queued_ns,id,effect_id,started_ns,ended_ns,run_ns,cpu_ns,
                    alloc_calls,alloc_bytes,prepare_alloc_calls,prepare_alloc_bytes,waits,cancel_requested_ns,cancel_done_ns,stop_tries,
                    declared_bytes,peak_bytes,retained_bytes,gave_way,refusals,ready_ns,task,wait,outcome,slices,reserved_bytes,host_ns,paused_cpu_ns,paused_memory_ns,
                    restarts,clock_deliveries,tail_deliveries,host_stops,max_host_call_ns,max_host_gap_ns,
                    arena_peak_usable,arena_peak_committed,host_peak_bytes,stack_peak_bytes,released_bytes,released_by)
                VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,NULLIF(?14,-1),NULLIF(?15,-1),?16,?17,?18,?19,?20,?21,?22,?23,?24,?25,CASE WHEN ?7=0 THEN 0 ELSE 1+?13+?20 END,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,'owner')
                """, numbers, [try record.text(), try record.text(), try record.text()])
        case .allocTotals:
            var numbers = [thread, at]
            for _ in 0..<13 { numbers.append(try record.integer()) }
            // Idle worker operations can publish several deltas for turn 0.
            try insert("""
                INSERT INTO alloc_totals(id,thread_id,turn_id,start_ns,end_ns,allocs,reallocs,frees,
                    allocated_bytes,released_bytes,class_64,class_1k,class_64k,class_1m,class_large)
                VALUES(?3,?1,?4,?2,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15)
                ON CONFLICT(thread_id,turn_id) DO UPDATE SET end_ns=excluded.end_ns,
                    allocs=allocs+excluded.allocs,reallocs=reallocs+excluded.reallocs,frees=frees+excluded.frees,
                    allocated_bytes=allocated_bytes+excluded.allocated_bytes,
                    released_bytes=released_bytes+excluded.released_bytes,class_64=class_64+excluded.class_64,
                    class_1k=class_1k+excluded.class_1k,class_64k=class_64k+excluded.class_64k,
                    class_1m=class_1m+excluded.class_1m,class_large=class_large+excluded.class_large
                """, numbers)
        case .arenaReleased:
            let id = try record.integer()
            let job = try record.integer()
            let bytes = try record.integer()
            let blocks = try record.integer()
            try insert("""
                INSERT INTO arena_released(id,thread_id,ts_ns,job_id,usable_bytes,blocks)
                VALUES(?1,?2,?3,?4,?5,?6)
                """, [id, thread, at, job, bytes, blocks])
        case .logs:
            let id = try record.integer()
            let turn = try record.integer()
            let kind = try record.text()
            let level = kind == "expect_failed" ? "expect" : kind == "crashed" ? "crash" : kind
            try insert("""
                INSERT INTO logs(id,thread_id,turn_id,at_ns,kind,message,ts_ns,level,text)
                VALUES(?1,?2,?3,?4,?5,?6,?4,?7,?6)
                """, [id, thread, turn, at], [kind, try record.text(), level])
        case .transitions:
            let turn = try record.integer()
            let model = try record.text()
            let instance = try record.text()
            let action = try record.text()
            try insert("""
                INSERT INTO transitions(seq,thread_id,at_ns,turn_id,kind,model,instance,action,args)
                VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9)
                """, [seq, thread, at, turn], [action.isEmpty ? "snapshot" : "step", model, instance, action, try record.text()])
        }
    }

    func summary() throws -> String? {
        try ObserveSummary(db: db).render(completing: deferringCompletion)
    }

    private func buildDetailIndexes() throws -> Bool {
        guard options.detail == .full else { return false }
        try db.execute("SAVEPOINT detail_indexes")
        try db.execute("CREATE INDEX allocations_by_address ON allocations (address, ts_ns, id)")
        let limited = try fileBytes() > outputLimit
        if limited { try db.execute("ROLLBACK TO detail_indexes") }
        try db.execute("RELEASE detail_indexes")
        if !limited { try metadata("deferred_indexes", "built") }
        outputBytes = try fileBytes()
        return limited
    }

    /// The data rows and counters have committed and the readback has
    /// returned. Publish the index, shutdown and family verdicts together.
    func publishCompletion() throws {
        guard deferringCompletion else { return }
        var limited = false
        try transaction {
            limited = try buildDetailIndexes()
            if limited {
                try writeIncompleteState(.outputLimit)
                try db.execute("UPDATE recorder_health SET output_limited=1;")
            } else {
                try metadata("final_state", "complete")
                try metadata("clean_shutdown", "1")
                try db.execute("""
                    UPDATE measurement_status SET status='complete', reason=''
                        WHERE status='partial' AND reason='Awaiting the exit summary.';
                    """)
                try insert("UPDATE measurement_status SET reason=?1 WHERE family='input' AND status='complete'",
                           [], [Self.inputReason])
            }
            try insert("UPDATE recorder_health SET output_bytes=?1", [outputBytes])
        }
        deferringCompletion = false
        closeLog()
        if limited { throw ObserveFinalOutputLimit() }
    }

    private func writeIncompleteState(_ state: ObserveWriterState) throws {
        try metadata("final_state", state.rawValue)
        try metadata("clean_shutdown", "0")
        try db.execute("UPDATE measurement_status SET status='partial', reason='\(state.rawValue)' WHERE status='complete' OR reason='Awaiting the exit summary.';")
    }

    func markIncomplete(_ state: ObserveWriterState) throws {
        try transaction {
            try writeIncompleteState(state)
            if state == .recorderFailed { try db.execute("UPDATE recorder_health SET writer_failed=1;") }
        }
        closeLog()
    }

    func finish(_ final: ObserveFinal, deferCompletion: Bool = false) throws {
        deferringCompletion = deferCompletion && final.state == .complete
        let duration = Int64(HostClock.now() - origin)
        let omitted = final.dropped.reduce(0, +)
        var state = final.state
        let failed: Int64 = final.state == .recorderFailed ? 1 : 0
        try transaction {
            try insertGaps(final.lost)
            try metadata("stopped_seq", String(final.stoppedSequence))
            if let cutoff = final.allocationWorkloadCutoff {
                try metadata("alloc_workload_cutoff_ns", String(cutoff))
            }
            if let nodes = final.nodes {
                try metadata("nodes_removed", String(nodes.removed))
                try metadata("nodes_kept", String(nodes.kept))
            }
            if !deferringCompletion {
                if state == .complete, try buildDetailIndexes() { state = .outputLimit }
                try metadata("final_state", state.rawValue)
                try metadata("clean_shutdown", state == .complete ? "1" : "0")
            }
            try metadata("roc_peak_bytes", String(final.rocPeakBytes))
            try metadata("process_cpu_ns", String(HostClock.processorTime(RUSAGE_SELF)))
            try insert("UPDATE threads SET exited_ns=?1 WHERE id=?2", [duration, ui])
            for family in ObserveFamily.allCases {
                if required(family) == "standard" && options.detail == .summary { continue }
                if required(family) == "full" && options.detail != .full { continue }
                let index = Int(family.rawValue)
                let dropped = final.dropped[index]
                if family == .audioClicks, !final.timedAudio, measured[index] == 0, dropped == 0 {
                    try status(family.name, "not_recorded", "Audio timing was not active on a real output.")
                    continue
                }
                if family == .specSteps, measured[index] == 0, dropped == 0 {
                    for table in [family.name] + Self.specStepDetails {
                        try status(table, "not_recorded", "No measured spec steps were recorded.")
                    }
                    continue
                }
                let complete = dropped == 0 && state == .complete
                var reason = complete ? (deferringCompletion ? "Awaiting the exit summary." : "")
                    : dropped > 0 ? "Records were dropped." : state.rawValue
                if family == .input && !(complete && deferringCompletion) {
                    reason += reason.isEmpty ? Self.inputReason : " " + Self.inputReason
                }
                let rows: Int64
                switch family {
                case .threads: rows = Int64(threads.count)
                case .allocTotals: rows = try scalar("SELECT COUNT(*) FROM alloc_totals")
                case .requestWork: rows = try scalar("SELECT COUNT(*) FROM request_work")
                default: rows = measured[index]
                }
                try status(family.name, complete && !deferringCompletion ? "complete" : "partial", reason, detail: required(family),
                           dropped: dropped, rows: rows)
                if family == .syncs {
                    // A gap counts omitted syncs. A dropped frame cannot tell
                    // the sink how many work rows it would have inserted.
                    try status("sync_work", complete && !deferringCompletion ? "complete" : "partial", reason,
                               detail: "summary", dropped: dropped, rows: try scalar("SELECT COUNT(*) FROM sync_work"))
                    if options.sentry {
                        try status("findings", complete && !deferringCompletion ? "complete" : "partial", reason,
                                   detail: "summary", dropped: dropped, rows: try scalar("SELECT COUNT(*) FROM findings"))
                    }
                }
                if family == .specSteps {
                    for table in Self.specStepDetails {
                        try status(table, complete && !deferringCompletion ? "complete" : "partial", reason,
                                   detail: "summary", dropped: dropped, rows: try scalar("SELECT COUNT(*) FROM \(table)"))
                    }
                }
                // A paint duration lives in the closing tick. A missing tick
                // can be a missing paint even if its frame arrived intact.
                if family == .ticks {
                    let paints = try scalar("SELECT COUNT(*) FROM ticks WHERE kind='paint' AND paint_ns>0")
                    try status("paint", complete && !deferringCompletion ? "complete" : "partial",
                               dropped > 0 ? "Tick records were dropped." : reason, detail: "summary", rows: paints)
                }
            }
            let samplesLost = final.dropped[Int(ObserveFamily.samples.rawValue)] > 0
            let cpuComplete = state == .complete && !samplesLost && missedThreadReads == 0
            let cpuReason = if samplesLost { "Process samples were dropped." }
                else if missedThreadReads > 0 { "Thread CPU time could not be read." }
                else if cpuComplete { deferringCompletion ? "Awaiting the exit summary." : "" }
                else { state.rawValue }
            try status("thread_samples", cpuComplete && !deferringCompletion ? "complete" : "partial", cpuReason,
                       detail: "summary", dropped: missedThreadReads, rows: try scalar("SELECT COUNT(*) FROM thread_samples"))
            // Shared queries cross-join the single writer summary.
            try insert("""
                INSERT INTO recorder_health(key,value,id,transactions,chunks,chunk_high_water,summary_high_water_bytes,
                    output_bytes,rows_written,omitted_events,output_limited,writer_failed,writer_active_ns,writer_idle_ns,
                    waits,wait_ns)
                VALUES('rows_written',?1,1,?2,?2,?3,0,?4,?1,?5,?6,?7,?8,?9,?10,?11)
                """, [final.committed, final.batches, Int64(final.peakBytes), outputBytes,
                      omitted, state == .outputLimit ? 1 : 0, failed, activeNs, max(0, duration - activeNs), final.waits, final.waitNanoseconds])
        }
        if !deferringCompletion { closeLog() }
        if state != final.state { throw ObserveFinalOutputLimit() }
    }

    /// A file in WAL mode cannot be opened to read without its log beside
    /// it. Move the log into the finished capture, so that a copy of the one
    /// file is whole. A reader that has it open keeps the log.
    private func closeLog() { try? db.execute("PRAGMA journal_mode = DELETE") }
}
