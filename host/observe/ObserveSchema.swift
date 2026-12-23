/// The tables of a capture. Keep the platform columns alongside the common
/// columns so the same query can read captures from both hosts.
/// The reserved tables follow roc-native-windows/host/src/observe/schema.sql
/// (Copyright © 2026 Luke Boswell, UPL 1.0). See LICENSE.
enum ObserveSchema {
    /// `check -- tool --update` copies this to the tool, which reads no other.
    static let version = "15"
    static let create = """
        CREATE TABLE metadata (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        ) WITHOUT ROWID;

        CREATE TABLE threads (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            role TEXT NOT NULL,
            started_ns INTEGER NOT NULL,
            exited_ns INTEGER,
            os_tid INTEGER NOT NULL,
            first_ns INTEGER NOT NULL
        );

        CREATE TABLE ticks (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            window_id INTEGER NOT NULL,
            kind TEXT NOT NULL CHECK (kind IN ('deliver', 'paint', 'poll', 'other', 'scroll', 'show')),
            start_ns INTEGER NOT NULL,
            end_ns INTEGER NOT NULL,
            turn_ns INTEGER NOT NULL,
            apply_ns INTEGER NOT NULL,
            sync_ns INTEGER NOT NULL,
            layout_ns INTEGER NOT NULL,
            paint_ns INTEGER NOT NULL,
            effects_started INTEGER NOT NULL,
            effects_completed INTEGER NOT NULL,
            alloc_bytes INTEGER NOT NULL,
            alloc_calls INTEGER NOT NULL,
            free_calls INTEGER NOT NULL,
            live_bytes INTEGER NOT NULL,
            peak_live_bytes INTEGER NOT NULL,
            arrange_ns INTEGER NOT NULL DEFAULT 0,
            turns INTEGER NOT NULL,
            command_bytes INTEGER NOT NULL,
            rasters_queued INTEGER NOT NULL DEFAULT 0,
            forced_display_ns INTEGER NOT NULL DEFAULT 0,
            run_loop_id INTEGER NOT NULL DEFAULT 0,
            suspended_ns INTEGER NOT NULL DEFAULT 0,
            cpu_ns INTEGER NOT NULL DEFAULT 0,
            suspended_cpu_ns INTEGER NOT NULL DEFAULT 0,
            dispatched INTEGER NOT NULL DEFAULT 0 CHECK (dispatched IN (0, 1))
        );

        CREATE TABLE surface_frames (
            id INTEGER PRIMARY KEY,
            tick_id INTEGER NOT NULL REFERENCES ticks (id),
            surface_id INTEGER NOT NULL,
            surface TEXT NOT NULL,
            renderer TEXT NOT NULL CHECK (renderer IN ('metal', 'core-graphics')),
            refresh_ns INTEGER NOT NULL,
            target_ns INTEGER NOT NULL,
            drawn_for_ns INTEGER NOT NULL,
            draw_ns INTEGER NOT NULL,
            presented_ns INTEGER,
            gpu_ns INTEGER,
            skipped INTEGER NOT NULL CHECK (skipped IN (0, 1))
        );
        CREATE INDEX frames_by_tick ON surface_frames (tick_id);

        CREATE TABLE audio_clicks (
            id INTEGER PRIMARY KEY,
            heard_ns INTEGER NOT NULL,
            latency_ns INTEGER NOT NULL
        );

        CREATE TABLE turns (
            id INTEGER PRIMARY KEY,
            tick_id INTEGER NOT NULL REFERENCES ticks (id),
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            kind TEXT NOT NULL CHECK (kind IN ('mount', 'event', 'handles', 'effect-answer', 'opportunity', 'private')),
            node INTEGER NOT NULL,
            handler INTEGER NOT NULL,
            start_ns INTEGER NOT NULL,
            end_ns INTEGER NOT NULL,
            engine_ns INTEGER NOT NULL,
            apply_ns INTEGER NOT NULL,
            payload_bytes INTEGER NOT NULL,
            command_bytes INTEGER NOT NULL,
            coalesced INTEGER NOT NULL CHECK (coalesced IN (0, 1)),
            alloc_bytes INTEGER NOT NULL,
            alloc_calls INTEGER NOT NULL,
            answers INTEGER NOT NULL,
            effect_id INTEGER NOT NULL,
            cpu_ns INTEGER NOT NULL,
            engine_cpu_ns INTEGER NOT NULL,
            effects_started INTEGER NOT NULL,
            effects_start_ns INTEGER NOT NULL,
            readers_tested INTEGER NOT NULL
        );

        CREATE TABLE logs (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            turn_id INTEGER NOT NULL,
            at_ns INTEGER NOT NULL,
            kind TEXT NOT NULL CHECK (kind IN ('dbg', 'expect_failed', 'crashed', 'notice')),
            message TEXT NOT NULL,
            ts_ns INTEGER NOT NULL,
            level TEXT NOT NULL,
            text TEXT NOT NULL
        );

        CREATE TABLE gaps (
            seq_start INTEGER PRIMARY KEY,
            seq_end INTEGER NOT NULL,
            family TEXT NOT NULL,
            dropped INTEGER NOT NULL,
            id INTEGER NOT NULL,
            thread_id INTEGER NOT NULL,
            lost INTEGER NOT NULL,
            first_ns INTEGER,
            last_ns INTEGER
        ) WITHOUT ROWID;

        CREATE TABLE measurement_status (
            family TEXT PRIMARY KEY,
            status TEXT NOT NULL CHECK (status IN ('complete', 'partial', 'not_recorded', 'unavailable')),
            dropped INTEGER NOT NULL,
            reason TEXT NOT NULL,
            required_detail TEXT NOT NULL,
            rows_recorded INTEGER NOT NULL,
            omitted_events INTEGER NOT NULL
        ) WITHOUT ROWID;

        CREATE TABLE recorder_health (
            key TEXT PRIMARY KEY,
            value INTEGER NOT NULL,
            id INTEGER NOT NULL UNIQUE CHECK (id = 1),
            transactions INTEGER,
            chunks INTEGER,
            chunk_high_water INTEGER,
            summary_high_water_bytes INTEGER,
            output_bytes INTEGER,
            rows_written INTEGER,
            omitted_events INTEGER,
            output_limited INTEGER,
            writer_failed INTEGER,
            writer_error TEXT,
            writer_active_ns INTEGER,
            writer_idle_ns INTEGER,
            writer_cpu_ns INTEGER,
            waits INTEGER NOT NULL,
            wait_ns INTEGER NOT NULL
        ) WITHOUT ROWID;

        CREATE VIEW recorder_counters AS
            SELECT key, value FROM recorder_health
            UNION ALL SELECT 'transactions', transactions FROM recorder_health
            UNION ALL SELECT 'peak_buffer_bytes', chunk_high_water FROM recorder_health
            UNION ALL SELECT 'output_bytes', output_bytes FROM recorder_health
            UNION ALL SELECT 'omitted_events', omitted_events FROM recorder_health
            UNION ALL SELECT 'output_limited', output_limited FROM recorder_health
            UNION ALL SELECT 'writer_failed', writer_failed FROM recorder_health
            UNION ALL SELECT 'waits', waits FROM recorder_health
            UNION ALL SELECT 'wait_ns', wait_ns FROM recorder_health;

        CREATE TABLE transitions (
            seq INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            at_ns INTEGER NOT NULL,
            turn_id INTEGER NOT NULL,
            kind TEXT NOT NULL CHECK (kind IN ('step', 'snapshot')),
            model TEXT NOT NULL,
            instance TEXT NOT NULL,
            action TEXT NOT NULL,
            args TEXT NOT NULL
        );

        CREATE INDEX ticks_by_start ON ticks (start_ns);
        CREATE INDEX turns_by_tick ON turns (tick_id);
        CREATE INDEX turns_by_handler ON turns (node, handler);

        CREATE TABLE syncs (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            tick_id INTEGER NOT NULL REFERENCES ticks (id),
            start_ns INTEGER NOT NULL,
            end_ns INTEGER NOT NULL,
            turns INTEGER NOT NULL,
            command_bytes INTEGER NOT NULL,
            changed INTEGER NOT NULL,
            structure INTEGER NOT NULL,
            removed INTEGER NOT NULL,
            full_sync INTEGER NOT NULL,
            is_mount INTEGER NOT NULL DEFAULT 0,
            layout_ns INTEGER NOT NULL,
            arrange_ns INTEGER NOT NULL,
            paint_ns INTEGER NOT NULL,
            changed_paths TEXT NOT NULL,
            window_id INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX syncs_by_tick ON syncs (tick_id);

        CREATE TABLE sync_work (
            sync_id INTEGER NOT NULL REFERENCES syncs (id),
            op TEXT NOT NULL,
            count INTEGER NOT NULL,
            PRIMARY KEY (sync_id, op)
        ) WITHOUT ROWID;

        CREATE TABLE idle_work (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            window_id INTEGER NOT NULL,
            end_ns INTEGER NOT NULL,
            op TEXT NOT NULL,
            count INTEGER NOT NULL
        );

        CREATE TABLE size_requests (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            window_id INTEGER NOT NULL,
            sync_id INTEGER REFERENCES syncs (id),
            end_ns INTEGER NOT NULL,
            path TEXT NOT NULL,
            view TEXT NOT NULL,
            count INTEGER NOT NULL
        );
        CREATE INDEX size_requests_by_sync ON size_requests (sync_id);

        CREATE TABLE findings (
            id INTEGER PRIMARY KEY,
            sync_id INTEGER NOT NULL REFERENCES syncs (id),
            kind TEXT NOT NULL CHECK (kind IN ('per-node', 'whole-redraw', 'paint-in-sync')),
            op TEXT NOT NULL,
            value INTEGER NOT NULL,
            per_node INTEGER NOT NULL
        );
        CREATE INDEX findings_by_sync ON findings (sync_id);

        CREATE TABLE effects (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            effect_id INTEGER NOT NULL,
            kind INTEGER NOT NULL,
            event TEXT NOT NULL CHECK (event IN ('waiting', 'requested', 'queued', 'started', 'progress', 'completed', 'delivered', 'cancelled', 'timed-out')),
            ts_ns INTEGER NOT NULL,
            bytes INTEGER NOT NULL,
            outcome TEXT,
            turn_id INTEGER NOT NULL,
            request INTEGER NOT NULL
        );
        CREATE TABLE request_work (
            request INTEGER NOT NULL,
            part TEXT NOT NULL CHECK (part IN ('request', 'prepare', 'after-end')),
            op TEXT NOT NULL,
            count INTEGER NOT NULL,
            PRIMARY KEY (request, part, op)
        ) WITHOUT ROWID;
        CREATE INDEX effects_by_effect ON effects (effect_id, ts_ns);
        CREATE INDEX effects_by_request ON effects (request, ts_ns);
        CREATE INDEX effects_by_ts ON effects (ts_ns);

        CREATE TABLE spans (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            span TEXT NOT NULL,
            start_ns INTEGER NOT NULL,
            end_ns INTEGER NOT NULL,
            depth INTEGER NOT NULL,
            arg INTEGER NOT NULL
        );
        CREATE INDEX spans_by_start ON spans (start_ns);
        CREATE INDEX spans_by_thread ON spans (thread_id, start_ns);

        CREATE TABLE input (
            id INTEGER PRIMARY KEY,
            window_id INTEGER NOT NULL,
            msg INTEGER NOT NULL,
            os_time_ms INTEGER,
            received_ns INTEGER NOT NULL,
            turn_id INTEGER,
            turn_end_ns INTEGER,
            sync_id INTEGER,
            sync_end_ns INTEGER,
            painted_ns INTEGER
        );
        CREATE INDEX input_by_received ON input (received_ns);

        CREATE TABLE samples (
            id INTEGER PRIMARY KEY,
            ts_ns INTEGER NOT NULL,
            gdi_handles INTEGER NOT NULL,
            user_handles INTEGER NOT NULL,
            working_set INTEGER NOT NULL,
            private_bytes INTEGER NOT NULL,
            effects_queued INTEGER NOT NULL,
            workers_running INTEGER NOT NULL,
            raster_backlog INTEGER NOT NULL,
            storage_queued INTEGER NOT NULL,
            roc_live_bytes INTEGER NOT NULL,
            roc_peak_bytes INTEGER NOT NULL,
            threads_live INTEGER NOT NULL,
            recorder_bytes INTEGER NOT NULL,
            recorder_backlog_bytes INTEGER NOT NULL,
            threads_os INTEGER NOT NULL,
            wakeups INTEGER NOT NULL,
            fds_open INTEGER NOT NULL
        );
        CREATE INDEX samples_by_ts ON samples (ts_ns);

        CREATE TABLE handle_samples (
            sample_id INTEGER NOT NULL REFERENCES samples (id),
            kind TEXT NOT NULL,
            open INTEGER NOT NULL,
            PRIMARY KEY (sample_id, kind)
        ) WITHOUT ROWID;

        CREATE TABLE thread_samples (
            sample_id INTEGER NOT NULL REFERENCES samples (id),
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            user_ns INTEGER NOT NULL,
            kernel_ns INTEGER NOT NULL,
            PRIMARY KEY (sample_id, thread_id)
        ) WITHOUT ROWID;

        CREATE TABLE messages (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            tick_id INTEGER NOT NULL,
            msg INTEGER NOT NULL,
            hwnd INTEGER NOT NULL,
            start_ns INTEGER NOT NULL,
            end_ns INTEGER NOT NULL
        );
        CREATE INDEX messages_by_start ON messages (start_ns);

        CREATE TABLE native_calls (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            sync_id INTEGER NOT NULL,
            ts_ns INTEGER NOT NULL,
            op TEXT NOT NULL,
            hwnd INTEGER NOT NULL
        );
        CREATE INDEX native_calls_by_sync ON native_calls (sync_id);

        CREATE TABLE commands (
            turn_id INTEGER NOT NULL REFERENCES turns (id),
            opcode INTEGER NOT NULL,
            count INTEGER NOT NULL,
            bytes INTEGER NOT NULL,
            PRIMARY KEY (turn_id, opcode)
        ) WITHOUT ROWID;

        CREATE TABLE alloc_totals (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            turn_id INTEGER NOT NULL,
            start_ns INTEGER NOT NULL,
            end_ns INTEGER NOT NULL,
            allocs INTEGER NOT NULL,
            reallocs INTEGER NOT NULL,
            frees INTEGER NOT NULL,
            allocated_bytes INTEGER NOT NULL,
            released_bytes INTEGER NOT NULL,
            class_64 INTEGER NOT NULL,
            class_1k INTEGER NOT NULL,
            class_64k INTEGER NOT NULL,
            class_1m INTEGER NOT NULL,
            class_large INTEGER NOT NULL,
            UNIQUE (thread_id, turn_id)
        );
        CREATE INDEX alloc_totals_by_turn ON alloc_totals (turn_id);

        CREATE TABLE allocations (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            at_ns INTEGER NOT NULL,
            ts_ns INTEGER GENERATED ALWAYS AS (at_ns) VIRTUAL,
            kind TEXT NOT NULL CHECK (kind IN ('alloc', 'realloc', 'free')),
            address INTEGER NOT NULL,
            prior_address INTEGER,
            bytes INTEGER NOT NULL,
            prior_bytes INTEGER,
            turn_id INTEGER NOT NULL,
            weight INTEGER NOT NULL,
            prior_weight INTEGER NOT NULL
        );
        CREATE INDEX allocations_by_turn ON allocations (turn_id);

        CREATE TABLE worker_jobs (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            effect_id INTEGER NOT NULL,
            task TEXT NOT NULL,
            queued_ns INTEGER NOT NULL,
            started_ns INTEGER NOT NULL,
            ended_ns INTEGER NOT NULL,
            wait TEXT NOT NULL CHECK (wait IN ('none', 'cpu', 'memory')),
            declared_bytes INTEGER NOT NULL,
            reserved_bytes INTEGER NOT NULL,
            peak_bytes INTEGER NOT NULL,
            retained_bytes INTEGER NOT NULL,
            outcome TEXT NOT NULL CHECK (outcome IN ('ok', 'failed', 'cancelled', 'timeout', 'evicted', 'lost-crash', 'lost-memory')),
            run_ns INTEGER NOT NULL,
            cpu_ns INTEGER NOT NULL,
            host_ns INTEGER NOT NULL,
            paused_cpu_ns INTEGER NOT NULL,
            paused_memory_ns INTEGER NOT NULL,
            slices INTEGER NOT NULL,
            restarts INTEGER NOT NULL,
            clock_deliveries INTEGER NOT NULL,
            tail_deliveries INTEGER NOT NULL,
            host_stops INTEGER NOT NULL,
            max_host_call_ns INTEGER NOT NULL,
            max_host_gap_ns INTEGER NOT NULL,
            cancel_requested_ns INTEGER,
            cancel_done_ns INTEGER,
            arena_peak_usable INTEGER NOT NULL,
            arena_peak_committed INTEGER NOT NULL,
            host_peak_bytes INTEGER NOT NULL,
            stack_peak_bytes INTEGER NOT NULL,
            released_bytes INTEGER NOT NULL,
            released_by TEXT NOT NULL CHECK (released_by IN ('owner', 'claimant')),
            alloc_calls INTEGER NOT NULL,
            alloc_bytes INTEGER NOT NULL,
            prepare_alloc_calls INTEGER NOT NULL,
            prepare_alloc_bytes INTEGER NOT NULL,
            waits INTEGER NOT NULL,
            stop_tries INTEGER NOT NULL
        );
        CREATE INDEX worker_jobs_by_task ON worker_jobs (task);

        CREATE TABLE worker_slices (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            job_id INTEGER NOT NULL,
            effect_id INTEGER NOT NULL,
            start_ns INTEGER NOT NULL,
            end_ns INTEGER NOT NULL,
            end_reason TEXT NOT NULL CHECK (end_reason IN ('finished', 'slice', 'parked', 'cancelled', 'timeout', 'evicted', 'upkeep', 'crashed', 'out-of-memory')),
            ip INTEGER NOT NULL
        );
        CREATE INDEX worker_slices_by_job ON worker_slices (job_id, start_ns);

        CREATE TABLE preempt_ticker (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            ts_ns INTEGER NOT NULL,
            attempts INTEGER NOT NULL,
            deliveries INTEGER NOT NULL,
            refused_depth INTEGER NOT NULL,
            refused_fiber INTEGER NOT NULL,
            refused_outside INTEGER NOT NULL,
            refused_want INTEGER NOT NULL,
            retries INTEGER NOT NULL,
            upkeep INTEGER NOT NULL,
            apc_failures INTEGER NOT NULL
        );
        CREATE INDEX preempt_ticker_by_ts ON preempt_ticker (ts_ns);

        CREATE TABLE worker_budget (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            ts_ns INTEGER NOT NULL,
            budget INTEGER NOT NULL,
            reserved INTEGER NOT NULL,
            committed INTEGER NOT NULL,
            running INTEGER NOT NULL,
            waiting_cpu INTEGER NOT NULL,
            waiting_memory INTEGER NOT NULL,
            low_memory INTEGER NOT NULL
        );
        CREATE INDEX worker_budget_by_ts ON worker_budget (ts_ns);

        CREATE TABLE arena_released (
            id INTEGER PRIMARY KEY,
            thread_id INTEGER NOT NULL REFERENCES threads (id),
            ts_ns INTEGER NOT NULL,
            job_id INTEGER NOT NULL,
            usable_bytes INTEGER NOT NULL,
            blocks INTEGER NOT NULL
        );
        CREATE INDEX arena_released_by_job ON arena_released (job_id);

        CREATE TABLE main_thread (
            id INTEGER PRIMARY KEY,
            start_ns INTEGER NOT NULL,
            end_ns INTEGER NOT NULL,
            wait_ns INTEGER NOT NULL,
            tick_id INTEGER NOT NULL,
            turn_id INTEGER NOT NULL,
            turn_kind TEXT NOT NULL,
            working_ns INTEGER NOT NULL,
            own_threads_ns INTEGER NOT NULL,
            engine_own_threads_ns INTEGER NOT NULL,
            waiting_ns INTEGER NOT NULL,
            engine_waiting_ns INTEGER NOT NULL,
            recorder_ns INTEGER NOT NULL,
            suspended_ns INTEGER NOT NULL,
            unseen_ns INTEGER NOT NULL
        );
        CREATE INDEX main_thread_by_start ON main_thread (start_ns);

        CREATE TABLE input_waits (
            id INTEGER PRIMARY KEY,
            start_ns INTEGER NOT NULL,
            end_ns INTEGER NOT NULL,
            cpu_ns INTEGER NOT NULL
        );
        CREATE INDEX input_waits_by_start ON input_waits (start_ns);

        CREATE TABLE spec_rules (
            id INTEGER PRIMARY KEY,
            rule TEXT NOT NULL CHECK (rule IN ('limit', 'most-for-each', 'jobs', 'digest')),
            place TEXT NOT NULL,
            measure TEXT NOT NULL,
            most REAL NOT NULL CHECK (most > 0),
            fix TEXT NOT NULL,
            UNIQUE (rule, place, measure)
        );

        CREATE TABLE spec_steps (
            id INTEGER PRIMARY KEY,
            spec_file TEXT NOT NULL,
            test_name TEXT NOT NULL,
            step_text TEXT NOT NULL,
            line INTEGER NOT NULL,
            col INTEGER NOT NULL,
            start_ns INTEGER NOT NULL,
            end_ns INTEGER NOT NULL,
            peak_rss_bytes INTEGER NOT NULL,
            expectation TEXT NOT NULL,
            passed INTEGER
        );

        CREATE TABLE spec_step_work (
            step_id INTEGER NOT NULL REFERENCES spec_steps (id),
            op TEXT NOT NULL,
            count INTEGER NOT NULL,
            PRIMARY KEY (step_id, op)
        ) WITHOUT ROWID;

        CREATE TABLE spec_step_spans (
            step_id INTEGER NOT NULL REFERENCES spec_steps (id),
            phase TEXT NOT NULL CHECK (phase IN ('engine', 'apply', 'layout')),
            duration_ns INTEGER NOT NULL,
            PRIMARY KEY (step_id, phase)
        ) WITHOUT ROWID;
        """
}
