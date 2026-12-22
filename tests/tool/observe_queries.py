"""Check report values with Counter's driven capture and controlled comparisons."""
from contextlib import closing
from pathlib import Path
import sqlite3
import subprocess
import sys
from tempfile import TemporaryDirectory


def reports(db, name):
    source = Path(f"observatory/queries/{name}.sql").read_text(encoding="utf-8")
    statement = ""
    result = []
    for line in source.splitlines(keepends=True):
        statement += line
        if sqlite3.complete_statement(statement):
            result.append([dict(row) for row in db.execute(statement)])
            statement = ""
    assert not statement.strip(), (name, statement)
    return result


def check_turns(db, allocation_measured):
    groups = {
        (row["kind"], row["node"], row["handler"]): (row["bytes"], row["calls"])
        for row in db.execute(
            "SELECT kind, node, handler, SUM(alloc_bytes) bytes, SUM(alloc_calls) calls "
            "FROM turns GROUP BY kind, node, handler"
        )
    }
    (turns,) = reports(db, "turns")
    assert turns, "Counter must have recorded turns"
    for turn in turns:
        key = turn["kind"], turn["node"], turn["handler"]
        expected = groups[key] if allocation_measured else (None, None)
        assert (turn["alloc_bytes"], turn["alloc_calls"]) == expected, turn
        assert turn["evidence_status"] == "complete", turn
        if not allocation_measured:
            assert "allocation totals were not recorded" in turn["evidence_reason"], turn


def check_resources(db):
    (trend,) = reports(db, "resources")
    expected = list(db.execute(
        "SELECT id, working_set, private_bytes, roc_live_bytes, recorder_bytes "
        "FROM samples ORDER BY ts_ns, id"
    ))
    if expected:
        assert [row["id"] for row in trend] == [row["id"] for row in expected], trend
        for report, row in zip(trend, expected):
            assert report["resident_bytes"] == row["working_set"] and report["footprint_bytes"] == row["private_bytes"], report
            assert report["other_bytes_estimate"] == max(0, row["private_bytes"] - row["roc_live_bytes"] - row["recorder_bytes"]), report
    else:
        assert len(trend) == 1 and trend[0]["id"] is None, trend
    _, _, queues, _ = reports(db, "workers")
    for sample in queues:
        assert sample["max_raster_backlog"] is None and sample["max_storage_queued"] is None, sample
        assert "raster and storage queues were not measured" in sample["evidence_reason"], sample


def check_allocations(capture):
    with closing(sqlite3.connect(":memory:")) as db:
        capture.backup(db)
        db.row_factory = sqlite3.Row
        # A new worker gets an address the UI released in a moving
        # realloc, just before the UI enqueues its end of the old block.
        ui, turn = db.execute("SELECT thread_id,id FROM turns LIMIT 1").fetchone()
        db.execute("DELETE FROM allocations")
        db.execute("DELETE FROM metadata WHERE key='alloc_workload_cutoff_ns'")
        db.execute("DELETE FROM worker_jobs")
        db.execute("DELETE FROM alloc_totals")
        db.execute("INSERT INTO threads(id,name,role,started_ns,os_tid,first_ns) VALUES(-1,'roc-worker-1','worker',1,1,1)")
        db.execute("""
            INSERT INTO worker_jobs(thread_id,queued_ns,id,effect_id,started_ns,ended_ns,run_ns,task,wait,outcome,
                declared_bytes,reserved_bytes,peak_bytes,retained_bytes,host_ns,paused_cpu_ns,paused_memory_ns,
                slices,restarts,clock_deliveries,tail_deliveries,host_stops,max_host_call_ns,max_host_gap_ns,
                arena_peak_usable,arena_peak_committed,host_peak_bytes,stack_peak_bytes,released_bytes,released_by,
                alloc_calls,alloc_bytes,prepare_alloc_calls,prepare_alloc_bytes)
            VALUES(-1,1,?1,5,2,10,8,'resize','none','ok',0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,'owner',1,98304,0,0)
        """, (turn,))
        db.execute("""
            INSERT INTO alloc_totals(thread_id,turn_id,start_ns,end_ns,allocs,reallocs,frees,
                allocated_bytes,released_bytes,class_64,class_1k,class_64k,class_1m,class_large)
            VALUES(-1,?,2,10,1,1,0,98304,32768,0,0,2,0,0)
        """, (turn,))
        db.executemany("""
            INSERT INTO allocations(thread_id,turn_id,at_ns,kind,address,prior_address,bytes,prior_bytes,weight,prior_weight)
            VALUES(?,?,?,?,?,?,?,?,?,?)
        """, [
            (ui, turn, 1, "alloc",   16, None,   128,  None, 64,  0),
            (-1, turn, 2, "alloc",   16, None, 32768,  None, 64,  0),
            (ui, turn, 3, "realloc", 32,   16,   256,   128,  0, 64),
            (-1, turn, 4, "realloc", 16,   16, 65536, 32768,  1, 64),
        ])
        db.execute("UPDATE measurement_status SET status='complete',reason='' "
                   "WHERE family IN ('allocations','worker_jobs','alloc_totals','turns')")
        jobs = reports(db, "workers")[3]
        assert [(j["task"], j["alloc_calls"], j["alloc_bytes"], j["prepare_alloc_calls"], j["prepare_alloc_bytes"])
                for j in jobs] == [("resize", 1, 98304, 0, 0)], [dict(j) for j in jobs]
        _, _, owners, _, calls, blocks = reports(db, "allocations")
        assert [(r["owner"], r["allocs"]) for r in owners] == [("job resize", 1)], owners
        worker = next(r for r in calls if r["thread"] == "roc-worker-1")
        assert (worker["turn"], worker["allocs"], worker["reallocs"]) == ("job resize", 64, 1), worker
        assert [(r["owner"], r["state"], r["blocks"], r["live_mib"]) for r in blocks] == [
            ("job resize", "live", 1, 0.06)
        ], blocks
        db.execute("""
            INSERT INTO allocations(thread_id,turn_id,at_ns,kind,address,bytes,prior_bytes,weight,prior_weight)
            VALUES(-1,0,20,'free',16,0,65536,0,1)
        """)
        remaining = reports(db, "allocations")[-1]
        assert len(remaining) == 1 and remaining[0]["blocks"] is None, remaining

        # Both the UI and worker have state at the workload cutoff. The
        # earlier worker retirement and a new allocation during teardown
        # must not be counted. The other sections still read every row.
        db.execute("""
            INSERT INTO threads(id,name,role,started_ns,exited_ns,os_tid,first_ns)
            VALUES(-2,'roc-worker-2','worker',5,10,2,5)
        """)
        db.executemany("""
            INSERT INTO allocations(thread_id,turn_id,at_ns,kind,address,bytes,prior_bytes,weight,prior_weight)
            VALUES(?,?,?,?,?,?,?,?,?)
        """, [
            (ui, turn, 7,  "alloc", 48, 1048576,    None, 1, 0),
            (-2,    0, 8,  "alloc", 64, 2097152,    None, 1, 0),
            (-2,    0, 10, "free",  64,       0, 2097152, 0, 1),
            (ui,    0, 12, "free",  48,       0, 1048576, 0, 1),
            (ui, turn, 13, "alloc", 80, 4194304,    None, 1, 0),
        ])
        unbounded = reports(db, "allocations")
        db.execute("INSERT INTO metadata(key,value) VALUES('alloc_workload_cutoff_ns','12')")
        bounded = reports(db, "allocations")
        assert bounded[:-1] == unbounded[:-1], bounded
        assert len(bounded[-1]) == 2, bounded
        page, worker = bounded[-1]
        assert page["owner"].startswith("turn "), page
        assert (page["state"], page["blocks"], page["live_mib"]) == ("live", 1, 1.0), page
        assert (worker["owner"], worker["state"], worker["blocks"], worker["live_mib"]) == (
            "job resize", "live", 1, 0.06
        ), worker


def check_frames(capture):
    with closing(sqlite3.connect(":memory:")) as db:
        capture.backup(db)
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA foreign_keys=ON")
        db.execute("DELETE FROM surface_frames")
        db.execute("UPDATE measurement_status SET status='not_recorded' WHERE family='surface_frames'")
        for result in reports(db, "frames"):
            assert len(result) == 1 and result[0]["evidence_status"] == "not known", result
        db.execute("UPDATE measurement_status SET status='complete', reason='' WHERE family='surface_frames'")
        ticks = [row[0] for row in db.execute("SELECT id FROM ticks ORDER BY id LIMIT 4")]
        turn = db.execute("SELECT MIN(id) FROM turns").fetchone()[0]
        db.execute("UPDATE turns SET start_ns=0, end_ns=10")
        db.execute("UPDATE turns SET start_ns=202000000, end_ns=215000000 WHERE id=?", (turn,))
        # Insert callbacks in a different order from their paint ticks.
        db.executemany(
            "INSERT INTO surface_frames(id,tick_id,surface_id,surface,renderer,refresh_ns,target_ns,drawn_for_ns,"
            "draw_ns,presented_ns,gpu_ns,skipped) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
            [
                (3, ticks[2], 10, "F", "metal", 320000000, 330000000, 330000000, 8000000, None, None, 1),
                (2, ticks[1], 10, "F", "metal", 200000000, 210000000, 210000000, 2000000, 220000000, 3000000, 0),
                (1, ticks[0], 10, "F", "metal", 100000000, 110000000, 110000000, 1000000, 109000000, 5000000, 0),
                (4, ticks[3], 11, "S", "core-graphics", 100000000, 100000000, 100000000, 6000000, None, None, 0),
            ],
        )
        summary, late = reports(db, "frames")
        stats = {(r["surface"], r["metric"]): r for r in summary}
        assert set(stats) == {("F", m) for m in ("interval", "draw", "gpu", "offset")} | {("S", "draw")}, stats
        for metric, values in (("interval", (100, 120)), ("draw", (2, 8)), ("gpu", (3, 5)), ("offset", (-1, 10))):
            row = stats["F", metric]
            assert (row["p50_ms"], row["p95_ms"]) == values, row
            assert (row["frames"], row["skipped"], row["late"]) == (3, 1, 1), row
        assert [r["frame_id"] for r in late] == [2, 1], late
        assert late[0]["turn_id"] == turn and late[0]["overlap_ms"] == 13 and late[1]["turn_id"] is None, late
        # Crossing between the synthetic clock and a live display is not a refresh interval.
        db.execute("UPDATE surface_frames SET target_ns=refresh_ns WHERE id=2")
        stats, _ = reports(db, "frames")
        assert all(row["metric"] != "interval" for row in stats), stats
        db.execute("UPDATE surface_frames SET target_ns=refresh_ns")
        db.execute("UPDATE measurement_status SET status='partial', omitted_events=2 WHERE family='surface_frames'")
        summary, late = reports(db, "frames")
        assert all(r["metric"] != "offset" and r["evidence_status"] == "partial: 2 omitted" for r in summary), summary
        assert late[0]["frame_id"] is None and late[0]["evidence_status"] == "partial: 2 omitted", late

        # Same-label surfaces run at 16 ms, phase shifted by 8 ms.
        # The oldest presentation has the largest offset from target.
        db.execute("DELETE FROM surface_frames")
        for index in range(24):
            refresh = index * 8_000_000
            db.execute(
                "INSERT INTO surface_frames(id,tick_id,surface_id,surface,renderer,refresh_ns,target_ns,"
                "drawn_for_ns,draw_ns,presented_ns,skipped) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                (index, ticks[index // 6], 1 + index % 2, "Plot", "metal", refresh, refresh + 1_000_000,
                 refresh, 1000, refresh + (6_000_000 if index == 0 else 2_000_000), 0),
            )
        summary, newest = reports(db, "frames")
        assert [(r["surface_id"], r["frames"], r["p50_ms"]) for r in summary if r["metric"] == "interval"] == [
            (1, 12, 16.0), (2, 12, 16.0),
        ], summary
        assert [r["frame_id"] for r in newest] == list(range(23, 3, -1)), newest


def check_sync_paint(capture):
    # macOS paints on its display link. Windows measures paint within a sync.
    with closing(sqlite3.connect(":memory:")) as db:
        capture.backup(db)
        db.row_factory = sqlite3.Row
        overview, _, slow, _ = reports(db, "syncs")
        assert slow and overview, "Counter must have recorded syncs"
        # Three findings for one counter must keep all three identities
        # and their individual values, limits and affected paths.
        ids = [row[0] for row in db.execute("SELECT id FROM syncs ORDER BY id LIMIT 3")]
        assert len(ids) == 3
        db.execute("DELETE FROM findings")
        db.execute("UPDATE measurement_status SET status='complete', reason='' WHERE family='findings'")
        expected = []
        for index, sync in enumerate(ids):
            paths = f"row-{index}"
            value, limit = [(605, 256), (571, 416), (835, 288)][index]
            db.execute("UPDATE syncs SET changed_paths=? WHERE id=?", (paths, sync))
            db.execute("INSERT INTO findings(sync_id,kind,op,value,per_node) VALUES(?,'per-node','attr-apply',?,?)",
                       (sync, value, limit))
            expected.append((sync, value, limit, paths))
        findings = reports(db, "syncs")[-1]
        assert [(r["sync_id"], r["value"], r["allowance"], r["changed_paths"])
                for r in findings] == expected, findings
        for row in overview + slow:
            assert row["paint_ms"] is None and "paint timings were not recorded" in row["evidence_reason"], row
        db.execute("UPDATE metadata SET value='windows' WHERE key='platform'")
        db.execute("UPDATE syncs SET paint_ns=1000000")
        overview, _, slow, _ = reports(db, "syncs")
        assert overview[0]["paint_ms"] == db.execute("SELECT COUNT(*) FROM syncs").fetchone()[0], overview
        for row in overview + slow:
            assert "paint timings were not recorded" not in row["evidence_reason"], row
        assert all(row["paint_ms"] == 1 for row in slow), slow


def check_effect_reuse(capture):
    # Two uses of the same wire id can belong to different pages and kinds.
    # Equal timestamps must still respect the recorder's insertion order.
    with closing(sqlite3.connect(":memory:")) as db:
        capture.backup(db)
        db.row_factory = sqlite3.Row
        db.execute("DELETE FROM effects")
        db.execute("UPDATE measurement_status SET status = 'complete', reason = '' WHERE family = 'effects'")
        thread = db.execute("SELECT id FROM threads WHERE role='ui' LIMIT 1").fetchone()[0]
        events = [
            (1, "requested", 0, None, 7),
            (1, "completed", 1000000, "ok", 0),
            (1, "delivered", 2000000, None, 8),
            (13, "requested", 2000000, None, 9),
            (13, "queued", 3000000, None, 0),
            (13, "started", 4000000, None, 0),
            (13, "completed", 5000000, "failed", 0),
            (13, "delivered", 6000000, None, 10),
            (1, "requested", 7000000, None, 11),
            (1, "timed-out", 8000000, "timeout", 0),
            (1, "delivered", 8000000, None, 12),
        ]
        db.executemany(
            "INSERT INTO effects(id,thread_id,effect_id,kind,event,ts_ns,bytes,outcome,turn_id) "
            "VALUES(?,?,1,?,?,?,0,?,?)",
            [(i, thread, *event) for i, event in enumerate(events, start=1)],
        )
        timings, counts, longest = reports(db, "effects")
        assert [(r["kind"], r["requested"], r["delivered"]) for r in counts] == [(1, 2, 2), (13, 1, 1)], counts
        assert counts[0]["timed_out"] == 1 and counts[1]["failed"] == 1, counts
        assert [(r["kind_name"], r["p95_ms"]) for r in timings if r["metric"] == "total"] == [
            ("http", 2.0), ("file digest", 4.0)
        ], timings
        assert [(r["requested_in_turn"], r["delivered_in_turn"], r["outcome"]) for r in longest] == [
            (9, 10, "failed"), (7, 8, "ok"), (11, 12, "timeout")
        ], longest


def check_run_loop(capture):
    with closing(sqlite3.connect(":memory:")) as db:
        capture.backup(db)
        db.row_factory = sqlite3.Row
        db.execute("DELETE FROM ticks")
        # One delivery spans two sibling loops. It resumes between them,
        # while two host ticks overlap in the first nested loop.
        db.execute(
            """
            INSERT INTO ticks(id,thread_id,window_id,kind,start_ns,end_ns,turn_ns,apply_ns,
                sync_ns,layout_ns,paint_ns,effects_started,effects_completed,alloc_bytes,alloc_calls,
                free_calls,live_bytes,peak_live_bytes,turns,command_bytes,run_loop_id,suspended_ns)
            SELECT id, (SELECT id FROM threads WHERE role='ui'), 0, kind, begin*1000000, end*1000000,
                   0,0,0,0,0,0,0,0,0,0,0,0,0,0,loop,CASE WHEN id=7 THEN 20000000 ELSE 0 END
            FROM (SELECT 1 AS id, 'poll' AS kind, 0 AS begin, 10 AS end, 0 AS loop
                  UNION ALL SELECT 2, 'poll', 10, 20, 1
                  UNION ALL SELECT 3, 'poll', 20, 30, 0
                  UNION ALL SELECT 4, 'poll', 30, 40, 2
                  UNION ALL SELECT 5, 'poll', 40, 50, 0
                  UNION ALL SELECT 6, 'poll', 50, 60, 0
                  UNION ALL SELECT 7, 'deliver', 6, 44, 0
                  UNION ALL SELECT 8, 'paint', 12, 16, 1
                  UNION ALL SELECT 9, 'deliver', 13, 15, 1)
            """
        )
        (slow,) = reports(db, "slow_ticks")
        poll = {r["tick_id"]: (r["host_ticks_ms"], r["appkit_system_ms"], r["dominant_phase"])
                for r in slow if r["kind"] == "poll"}
        assert poll == {
            1: (4, 6, "AppKit and system"),
            2: (4, 6, "AppKit and system"),
            3: (10, 0, "host ticks"),
            4: (0, 10, "AppKit and system"),
            5: (4, 6, "AppKit and system"),
            6: (0, 10, "AppKit and system"),
        }, slow
        parent = next(r for r in slow if r["tick_id"] == 7)
        assert (parent["duration_ms"], parent["suspended_ms"], parent["dominant_phase"], parent["host_other_ms"]) == (
            18, 20, "host active", None
        ), parent
        _, (rates,) = reports(db, "summary")
        assert rates["busy_pct"] == 36.67, rates

        with TemporaryDirectory(dir="build") as directory:
            comparison = Path(directory) / "nested.db"
            db.commit()
            with closing(sqlite3.connect(comparison)) as other:
                db.backup(other)
                other.execute("UPDATE ticks SET suspended_ns = 0 WHERE id = 7")
                other.commit()
            db.execute("ATTACH DATABASE ? AS other", (str(comparison),))
            _, totals, _ = reports(db, "compare")
            busy = next(r for r in totals if r["stat"] == "busy_ms")
            assert (busy["a"], busy["b"]) == (22, 42), busy

            for schema in ("main", "other"):
                db.execute(f"DELETE FROM {schema}.ticks WHERE kind <> 'poll'")
            _, totals, _ = reports(db, "compare")
            busy = next(r for r in totals if r["stat"] == "busy_ms")
            assert (busy["a"], busy["b"], busy["change"]) == (0, 0, 0), busy

            db.execute("DELETE FROM other.ticks")
            _, totals, _ = reports(db, "compare")
            busy = next(r for r in totals if r["stat"] == "busy_ms")
            assert (busy["a"], busy["b"], busy["change"]) == (0, None, None), busy
            db.commit()
            db.execute("DETACH DATABASE other")

        db.execute("UPDATE measurement_status SET status='complete' WHERE family='input'")
        db.execute("UPDATE metadata SET value='100000000000' WHERE key='clock_origin_ns'")
        db.execute("DELETE FROM input")
        db.executemany(
            "INSERT INTO input(id,window_id,msg,os_time_ms,received_ns,turn_id,turn_end_ns,"
            "sync_id,sync_end_ns,painted_ns) VALUES(?,1,?,?,?,?,?,?,?,?)",
            [(1, 10, 100001, 3000000, 7, 6000000, 8, 11000000, 13000000),
             (2, 5, None, 14000000, 9, 17000000, None, None, None)],
        )
        (inputs,) = reports(db, "input_latency")
        assert [(r["event_type"], r["queue_ms"], r["turn_ms"], r["sync_ms"], r["painted_ms"])
                for r in inputs] == [("keyDown", 2, 3, 8, 10), ("mouseMoved", None, 3, None, None)], inputs


def check_capture(db):
    check_effect_reuse(db)
    check_resources(db)
    expected = {
        row["id"]: (row["apply_ms"], row["host_other_ms"])
        for row in db.execute(
            "SELECT id, ROUND(apply_ns / 1000000.0, 2) apply_ms, "
            "CASE WHEN kind <> 'poll' AND suspended_ns = 0 THEN "
            "ROUND(MAX(end_ns - start_ns - turn_ns - apply_ns - sync_ns, 0) / 1000000.0, 2) END host_other_ms "
            "FROM ticks ORDER BY MAX(end_ns - start_ns - suspended_ns, 0) DESC, id LIMIT 20"
        )
    }
    (slow,) = reports(db, "slow_ticks")
    assert {row["tick_id"] for row in slow} == expected.keys(), slow
    for tick in slow:
        assert (tick["apply_ms"], tick["host_other_ms"]) == expected[tick["tick_id"]], tick
        assert tick["evidence_status"] == "complete" and tick["paint_ms"] is None, tick
    durations, (rates,) = reports(db, "summary")
    assert rates["evidence_status"] == "complete", rates
    assert rates["rasters_queued"] is None, rates
    assert "raster queue counts were not recorded" in rates["evidence_reason"], rates
    paint = next(row for row in durations if row["metric"] == "paint")
    assert paint["evidence_status"] == "complete" and paint["count"] == 0, paint
    measured = db.execute(
        "SELECT EXISTS (SELECT 1 FROM measurement_status "
        "WHERE family = 'alloc_totals' AND status IN ('complete', 'partial'))"
    ).fetchone()[0]
    check_turns(db, measured)
    if not measured:
        assert rates["alloc_bytes_per_s"] is None, rates
        assert all(tick["alloc_bytes"] is None for tick in slow), slow


def controlled_capture(capture, path, duration, allocation_status):
    with closing(sqlite3.connect(path)) as db:
        capture.backup(db)
        # Simulate a pair of earlier captures without paint instrumentation.
        db.execute("DELETE FROM measurement_status WHERE family = 'paint'")
        db.execute("UPDATE ticks SET end_ns = start_ns + ?", (duration,))
        db.execute("UPDATE turns SET end_ns = start_ns + ?, alloc_bytes = 512, alloc_calls = 4", (duration,))
        db.execute(
            "UPDATE measurement_status SET status = ?, reason = '' WHERE family = 'alloc_totals'",
            (allocation_status,),
        )
        db.execute("UPDATE measurement_status SET status = 'not_recorded' WHERE family = 'sync_work'")
        db.commit()


def check_sync_omissions(before, after):
    cases = (
        (before, "macos", {"syncs": 1, "sync_work": 1, "findings": 1, "ticks": 7, "turns": 11}, 1, 1),
        (after, "windows", {"syncs": 3, "sync_work": 5, "findings": 2}, 8, 5),
    )
    for path, platform, losses, expected, lost_findings in cases:
        with closing(sqlite3.connect(path)) as db:
            db.row_factory = sqlite3.Row
            db.execute("UPDATE metadata SET value=? WHERE key='platform'", (platform,))
            db.executemany(
                "UPDATE measurement_status SET status='partial', omitted_events=?, dropped=? WHERE family=?",
                [(count, count, family) for family, count in losses.items()],
            )
            _, counters, _, findings = reports(db, "syncs")
            assert findings and all(row["evidence_status"] == f"partial: {lost_findings} omitted" for row in findings), [
                dict(row) for row in findings
            ]
            assert counters and all(row["evidence_status"] == f"partial: {expected} omitted" for row in counters), counters
            db.commit()

    with closing(sqlite3.connect(before)) as db:
        db.row_factory = sqlite3.Row
        db.execute("ATTACH DATABASE ? AS other", (str(after),))
        _, totals, _ = reports(db, "compare")
        total = {row["stat"]: row for row in totals}
        for name, omitted in (("syncs", 4), ("sync_work", 6), ("sync_work_per_sync", 9), ("turns_per_s", 18)):
            row = total[name]
            assert row["evidence_status"] == f"partial: {omitted} omitted", row


def check_comparison(capture, directory):
    before, after = directory / "before.db", directory / "after.db"
    controlled_capture(capture, before, 6000, "not_recorded")
    controlled_capture(capture, after, 14000, "complete")
    with closing(sqlite3.connect(after)) as measured:
        measured.row_factory = sqlite3.Row
        check_turns(measured, True)
    with closing(sqlite3.connect(before)) as db:
        db.row_factory = sqlite3.Row
        check_turns(db, False)
        db.execute("ATTACH DATABASE ? AS other", (str(after),))
        distributions, totals, _handlers = reports(db, "compare")
    distribution = {(row["metric"], row["stat"]): row for row in distributions}
    for metric in ("tick", "turn"):
        for stat in ("p50_ms", "p95_ms", "max_ms"):
            row = distribution[metric, stat]
            assert row["evidence_status"] == "complete", row
            assert (row["a"], row["b"], row["change"], row["change_pct"]) == (0.01, 0.01, 0.01, 133.33), row
    for stat in ("count", "p50_ms", "p95_ms", "max_ms"):
        row = distribution["paint", stat]
        assert row["evidence_status"] == "not known", row
        assert all(row[col] is None for col in ("a", "b", "change", "change_pct")), row
        assert "paint timings were not recorded" in row["evidence_reason"], row
    total = {row["stat"]: row for row in totals}
    for stat in ("span_ms", "busy_ms", "turns", "turn_ms", "turns_per_s", "command_bytes"):
        assert total[stat]["evidence_status"] == "complete", total[stat]
    for stat in ("busy_ms", "turn_ms"):
        assert total[stat]["change_pct"] == 133.33, total[stat]
    allocation = total["alloc_bytes_per_turn"]
    assert allocation["evidence_status"] == "not known" and "alloc_totals=not_recorded" in allocation["evidence_reason"], allocation
    assert (allocation["a"], allocation["b"], allocation["change_pct"]) == (None, 512, None), allocation
    assert total["sync_work"]["evidence_status"] == "not known", total["sync_work"]
    check_sync_omissions(before, after)



def check_old_spec_steps(db, directory):
    version = db.execute("SELECT value FROM metadata WHERE key='schema_version'").fetchone()[0]
    legacy = directory / "legacy-spec-steps.db"
    with closing(sqlite3.connect(legacy)) as copy:
        copy.executescript("""
            CREATE TABLE metadata(key TEXT, value TEXT);
            CREATE TABLE spec_steps(
                id INTEGER PRIMARY KEY, spec_file TEXT, test_name TEXT, step_text TEXT,
                line INTEGER, col INTEGER, start_ns INTEGER, end_ns INTEGER,
                peak_rss_bytes INTEGER, expectation TEXT, passed INTEGER
            );
            CREATE TABLE spec_step_work(step_id INTEGER, op TEXT, count INTEGER);
            CREATE TABLE spec_step_spans(step_id INTEGER, span TEXT, total_ns INTEGER, calls INTEGER);
        """)
        copy.execute("INSERT INTO metadata VALUES ('schema_version', ?)", [version])
        copy.commit()
    result = subprocess.run(
        ["roc", str(Path("cli/main.roc").resolve()), "--", "observe", str(legacy.resolve()), "spec_steps"],
        cwd=directory,
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode != 0, result
    assert "This capture lacks the columns for measured spec work, so record the spec again with a current host to inspect it." in result.stderr, result
    assert not result.stdout, result


if __name__ == "__main__":
    capture = Path(sys.argv[1]).resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(capture, uri=True)) as db, TemporaryDirectory(dir="build") as tmp:
        db.row_factory = sqlite3.Row
        check_capture(db)
        check_sync_paint(db)
        check_run_loop(db)
        check_frames(db)
        check_allocations(db)
        check_comparison(db, Path(tmp))
        check_old_spec_steps(db, Path(tmp))
    print("Observatory phase timings, measurement evidence and comparison values passed.")
