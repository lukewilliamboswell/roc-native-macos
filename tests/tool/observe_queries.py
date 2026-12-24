"""Check report values with Counter's driven capture and controlled comparisons."""
from contextlib import closing
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
from tempfile import TemporaryDirectory


def reports(db, name, limits=None):
    if limits is not None:
        db.execute("DELETE FROM spec_rules")
        db.executemany("INSERT INTO spec_rules (rule, place, measure, most, fix) VALUES ('limit', ?, ?, ?, 'a.md')", limits)
    if name in ("findings", "rises"):
        db.executescript("DROP TABLE IF EXISTS temp.targets; DROP TABLE IF EXISTS temp.rooms;" + Path("observatory/queries/targets.sql").read_text(encoding="utf-8"))
    source = Path(f"observatory/queries/{name}.sql").read_text(encoding="utf-8")
    statement = ""
    result = []
    for line in source.splitlines(keepends=True):
        statement += line
        if sqlite3.complete_statement(statement):
            ran = db.execute(statement, {"seq": 10})
            if ran.description:
                result.append([dict(row) for row in ran])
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



def check_mounts(db, allocation_measured):
    turns = {}
    for turn in db.execute("SELECT id, tick_id, start_ns, end_ns, alloc_calls, alloc_bytes, command_bytes FROM turns ORDER BY start_ns, id"):
        turns.setdefault(turn["tick_id"], []).append(turn)
    expected = {}
    for sync in db.execute("SELECT id, tick_id, start_ns, end_ns FROM syncs").fetchall():
        views = {op: count for op, count in db.execute("SELECT op, count FROM sync_work WHERE sync_id = ?", (sync["id"],))}
        if not views.keys() & {"view-create", "view-remove"}:
            continue
        tick = turns.get(sync["tick_id"], [])
        turn = next((turn for turn in reversed(tick) if turn["start_ns"] <= sync["start_ns"]), None)
        if turn and sync["end_ns"] > turn["end_ns"]:
            turn = None
        key = sync["tick_id"], turn["id"] if turn else None
        made, removed = expected[key][:2] if key in expected else (0, 0)
        owner = "turn" if turn else "not divided" if tick else "no turn"
        expected[key] = made + views.get("view-create", 0), removed + views.get("view-remove", 0), owner, turn
    expected = {key: row for key, row in expected.items() if row[0]}
    families = [row[0] for row in db.execute("SELECT status FROM measurement_status WHERE family IN ('turns', 'syncs', 'sync_work')")]
    evidence = "complete" if families == ["complete"] * 3 else "not known"
    (mounts,) = reports(db, "mounts")
    assert expected and len(mounts) == min(40, len(expected)), mounts
    for row in mounts:
        made, removed, owner, turn = expected[row["tick_id"], row["turn_id"]]
        assert (row["views_made"], row["views_removed"], row["owner"], row["evidence_status"]) == (made, removed, owner, evidence), row
        assert row["command_bytes"] == (turn["command_bytes"] if turn else None), row
        rates = (row["alloc_calls"], row["alloc_bytes"], row["allocs_per_view"], row["bytes_per_view"], row["bytes_per_command_byte"])
        if turn and allocation_measured:
            calls, size, commands = turn["alloc_calls"], turn["alloc_bytes"], turn["command_bytes"]
            wanted = calls, size, calls / (made + removed), size / (made + removed), size / commands
            assert all(abs(got - want) <= 0.5 for got, want in zip(rates, wanted)), (row, wanted)
        else:
            assert rates == (None,) * 5, row
        assert allocation_measured or "allocation totals were not recorded" in row["evidence_reason"], row
    return mounts


def check_launch(db):
    """The phases of the start join without a gap, and hold the first turn."""
    (rows,) = reports(db, "launch")
    spans = db.execute("SELECT substr(span, 8) AS part, start_ns, end_ns FROM spans WHERE span GLOB 'launch-*' ORDER BY start_ns").fetchall()
    if not spans:
        assert [row["part"] for row in rows] == [None], rows
        return
    assert all(a["end_ns"] == b["start_ns"] for a, b in zip(spans, spans[1:])), [dict(s) for s in spans]
    assert [row["part"] for row in rows if row["within"] is None] == [s["part"] for s in spans], rows
    mount = next(s for s in spans if s["part"] == "mount")
    firsts = db.execute("SELECT span, start_ns, end_ns FROM spans WHERE span GLOB 'first-*' ORDER BY start_ns").fetchall()
    assert len({s["span"] for s in firsts}) == len(firsts) == len([r for r in rows if r["within"] == "applying commands"]), rows
    for a, b in zip(firsts, firsts[1:]):
        assert a["end_ns"] <= b["start_ns"], (dict(a), dict(b))
    assert all(mount["start_ns"] <= s["start_ns"] and s["end_ns"] <= mount["end_ns"] for s in firsts), rows


def check_mount_owners(capture, path):
    """A tick with two turns, one with an update after its turns, and one that ran no turn."""
    controlled_capture(capture, path, 6000, "complete")
    with closing(sqlite3.connect(path)) as db:
        db.row_factory = sqlite3.Row
        db.execute("UPDATE measurement_status SET status = 'complete' WHERE family = 'sync_work'")

        def copy(table, source, **changes):
            row = dict(db.execute(f"SELECT * FROM {table} WHERE id = (SELECT min(id) FROM {table} WHERE {source})").fetchone()) | changes
            db.execute(f"INSERT INTO {table} ({', '.join(row)}) VALUES ({', '.join('?' * len(row))})", list(row.values()))

        base = 10**15
        for tick, turns, updates in [
            (900001, [(0, 10), (20, 40)], [(5, 8, 3), (25, 35, 7)]),
            (900002, [(0, 10), (20, 40)], [(45, 50, 11)]),
            (900003, [], [(5, 8, 13)]),
        ]:
            copy("ticks", "1", id=tick, start_ns=base, end_ns=base + 60, turns=len(turns))
            for index, (start, end) in enumerate(turns):
                copy("turns", "kind = 'event'", id=tick * 10 + index, tick_id=tick, start_ns=base + start, end_ns=base + end, alloc_calls=100 + index, alloc_bytes=1000 * (index + 1))
            for index, (start, end, views) in enumerate(updates):
                copy("syncs", "1", id=tick * 10 + index, tick_id=tick, start_ns=base + start, end_ns=base + end, is_mount=0)
                db.execute("INSERT INTO sync_work (sync_id, op, count) VALUES (?, 'view-create', ?)", (tick * 10 + index, views))
            base += 1000
        added = {(row["tick_id"], row["turn_id"], row["owner"], row["views_made"], row["alloc_calls"]) for row in check_mounts(db, True) if row["tick_id"] > 900000}
        assert added == {
            (900001, 9000010, "turn", 3, 100), (900001, 9000011, "turn", 7, 101),
            (900002, None, "not divided", 11, None), (900003, None, "no turn", 13, None),
        }, added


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
    _, _, queues, _, _ = reports(db, "workers")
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
            INSERT INTO worker_jobs(thread_id,queued_ns,id,effect_id,started_ns,ended_ns,run_ns,cpu_ns,task,wait,outcome,
                declared_bytes,reserved_bytes,peak_bytes,retained_bytes,host_ns,paused_cpu_ns,paused_memory_ns,
                slices,restarts,clock_deliveries,tail_deliveries,host_stops,max_host_call_ns,max_host_gap_ns,
                arena_peak_usable,arena_peak_committed,host_peak_bytes,stack_peak_bytes,released_bytes,released_by,
                alloc_calls,alloc_bytes,prepare_alloc_calls,prepare_alloc_bytes,waits,stop_tries,gave_way,refusals,ready_ns)
            VALUES(-1,1,?1,5,2,10,8,3000000,'resize','none','ok',8388608,0,1572864,524288,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,'owner',1,98304,0,0,0,0,0,0,0)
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
        *_, jobs, tasks = reports(db, "workers")
        assert [(j["task"], j["alloc_calls"], j["alloc_bytes"], j["prepare_alloc_calls"], j["prepare_alloc_bytes"], j["cpu_ms"])
                for j in jobs] == [("resize", 1, 98304, 0, 0, 3.0)], [dict(j) for j in jobs]
        assert [(j["peak_mib"], j["task_peak_mib"], j["limit_mib"], j["kept_mib"]) for j in jobs] == [(1.5, 1.5, 8, 0.5)], [dict(j) for j in jobs]
        assert [(t["task"], t["jobs"], t["prepared"], t["alloc_bytes"]) for t in tasks] == [("resize", 1, 0, 98304)], tasks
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
            (3, "waiting", 0, None, 7),
            (3, "requested", 5000000, None, 8),
            (3, "completed", 5500000, "ok", 0),
            (3, "delivered", 6500000, None, 13),
            (8, "waiting", 1000000, None, 7),
            (8, "cancelled", 2000000, "cancelled", 0),
        ]
        db.executemany(
            "INSERT INTO effects(id,thread_id,effect_id,request,kind,event,ts_ns,bytes,outcome,turn_id) "
            "VALUES(?,?,?,?,?,?,?,0,?,?)",
            [(i, thread, 2**52 + i if event[1] == "waiting" else 1, sum(i >= first for first in (1, 4, 9, 12, 16)), *event)
             for i, event in enumerate(events, start=1)],
        )
        db.execute("DELETE FROM request_work")
        db.execute("UPDATE measurement_status SET status = 'complete', reason = '' WHERE family = 'request_work'")
        timings, counts, longest, work = reports(db, "effects")
        assert [r["op"] for r in work] == [None] and work[0]["evidence_status"] == "complete", work
        assert [(r["kind"], r["requested"], r["delivered"]) for r in counts] == [(1, 2, 2), (3, 1, 1), (8, 0, 0), (13, 1, 1)], counts
        assert counts[0]["timed_out"] == 1 and counts[3]["failed"] == 1, counts
        assert [(r["waited"], r["cancelled"], r["still_open"]) for r in counts] == [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 0, 0)], counts
        assert [(r["kind"], r["effects"], r["max_ms"]) for r in timings if r["metric"] == "slot wait"] == [(3, 1, 5.0)], timings
        assert [(r["kind_name"], r["p95_ms"]) for r in timings if r["metric"] == "total"] == [
            ("http", 2.0), ("timer", 6.5), ("file digest", 4.0)
        ], timings
        assert [(r["requested_in_turn"], r["delivered_in_turn"], r["outcome"]) for r in longest] == [
            (8, 13, "ok"), (9, 10, "failed"), (7, 8, "ok"), (11, 12, "timeout")
        ], longest
        assert (longest[0]["effect_id"], longest[0]["slot_wait_ms"], longest[0]["total_ms"]) == (1, 5.0, 6.5), longest
        # The third request did nothing, so the median of its kind is zero.
        db.executemany("INSERT INTO request_work(request,part,op,count) VALUES(?,?,?,?)",
                       [(1, "request", "main-wake", 4), (2, "after-end", "file-read", 2),
                        (2, "request", "file-read", 3), (2, "request", "file-read-bytes", 900)])
        work = reports(db, "effects")[3]
        assert [(r["kind"], r["part"], r["op"], r["requests"], r["p50"], r["max"], r["total"], r["most_in_request"]) for r in work] == [
            (1, "request", "main-wake", 2, 0, 4, 4, 1), (13, "request", "file-read", 1, 3, 3, 3, 2),
            (13, "request", "file-read-bytes", 1, 900, 900, 900, 2), (13, "after-end", "file-read", 1, 2, 2, 2, 2)
        ], work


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
            _, totals, *_ = reports(db, "compare")
            busy = next(r for r in totals if r["stat"] == "busy_ms")
            assert (busy["a"], busy["b"]) == (22, 42), busy

            for schema in ("main", "other"):
                db.execute(f"DELETE FROM {schema}.ticks WHERE kind <> 'poll'")
            _, totals, *_ = reports(db, "compare")
            busy = next(r for r in totals if r["stat"] == "busy_ms")
            assert (busy["a"], busy["b"], busy["change"]) == (0, 0, 0), busy

            db.execute("DELETE FROM other.ticks")
            _, totals, *_ = reports(db, "compare")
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
    check_mounts(db, measured)
    check_launch(db)
    if not measured:
        assert rates["alloc_bytes_per_s"] is None, rates
        assert all(tick["alloc_bytes"] is None for tick in slow), slow


def controlled_capture(capture, path, duration, allocation_status):
    with closing(sqlite3.connect(path)) as db:
        capture.backup(db)
        # Simulate a pair of earlier captures without paint instrumentation.
        db.execute("DELETE FROM measurement_status WHERE family = 'paint'")
        db.execute("UPDATE ticks SET end_ns = start_ns + ?1, cpu_ns = ?1", (duration,))
        db.execute("UPDATE turns SET end_ns = start_ns + ?1, cpu_ns = ?1, engine_cpu_ns = MIN(engine_ns, ?1), alloc_bytes = 512, alloc_calls = 4", (duration,))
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
        _, totals, *_ = reports(db, "compare")
        total = {row["stat"]: row for row in totals}
        for name, omitted in (("syncs", 4), ("sync_work", 6), ("sync_work_per_sync", 9), ("turns_per_s", 18)):
            row = total[name]
            assert row["evidence_status"] == f"partial: {omitted} omitted", row


MS = 1_000_000


def first_event(db):
    return db.execute("SELECT id, tick_id, start_ns FROM turns WHERE kind='event' ORDER BY start_ns, id LIMIT 1").fetchone()


def set_turn(db, turn, milliseconds, engine=0, schema="main"):
    """Give the turn its work and its tick no other."""
    end = turn["start_ns"] + round(milliseconds * MS)
    db.execute(f"UPDATE {schema}.turns SET end_ns=?, engine_ns=?, cpu_ns=?, engine_cpu_ns=? WHERE id=?", (end, round(engine * MS), round(milliseconds * MS), round(engine * MS), turn["id"]))
    db.execute(
        f"UPDATE {schema}.ticks SET start_ns=?, end_ns=?, cpu_ns=?, suspended_ns=0, suspended_cpu_ns=0, turns=1 WHERE id=?",
        (turn["start_ns"], end, round(milliseconds * MS), turn["tick_id"]),
    )


def comparable_capture(capture, path):
    controlled_capture(capture, path, 6000, "complete")
    with closing(sqlite3.connect(path)) as db:
        db.execute("UPDATE measurement_status SET status='complete' WHERE family IN ('sync_work', 'findings')")
        db.commit()


def saw(db, id, start, end, wait=0, tick=0, turn=0, **states):
    """What the sampler saw of one input wait, tick or turn, in nanoseconds."""
    states = {f"{state}_ns": states.get(state, 0) for state in
              ("working", "own_threads", "engine_own_threads", "waiting", "engine_waiting", "recorder", "suspended", "unseen")}
    db.execute(f"INSERT INTO main_thread (id, start_ns, end_ns, wait_ns, tick_id, turn_id, turn_kind, {', '.join(states)}) "
               f"VALUES ({', '.join('?' * (7 + len(states)))})", (id, start, end, wait, tick, turn, "event" if turn else "", *states.values()))


def check_findings(capture, directory):
    path = directory / "findings.db"
    comparable_capture(capture, path)
    with closing(sqlite3.connect(path)) as db:
        db.row_factory = sqlite3.Row
        turn = first_event(db)

        def found(milliseconds, engine=0, limits=()):
            set_turn(db, turn, milliseconds, engine)
            (rows,) = reports(db, "findings", limits)
            assert {row["evidence_status"] for row in rows} == {"complete"}, rows
            return [(row["verdict"], row["finding"], row["measured"]) for row in rows if row["place"] == "event 1"]

        assert found(16) == [], "a turn on its target is not a finding"
        assert found(17) == [("look", "miss", "whole turn")]
        assert found(160) == [("look", "miss", "whole turn")]
        assert found(161) == [("fails", "freeze", "whole turn")]
        assert found(101, 101) == [("fails", "freeze", "engine and Roc")]

        limit = [("event 1", "whole-turn", 20)]
        assert found(300, limits=limit) == [("accepted", "freeze", "whole turn")]
        assert found(640, limits=limit) == [("accepted", "freeze", "whole turn")], "a ceiling leaves room for a slower core"
        assert found(641, limits=limit) == [("over", "freeze", "whole turn")]
        assert found(1281, limits=limit) == [("fails", "freeze", "whole turn")], "twice the ceiling fails anywhere"
        assert found(100, limits=limit) == [("look", "miss", "whole turn")], "a near freeze still needs its limit"
        assert found(70, limits=limit)[-1] == ("unneeded", "limit", "whole turn")
        assert found(300, limits=[("event 11", "whole-turn", 20)])[0] == ("fails", "freeze", "whole turn")
        found(6, limits=[("event 11", "whole-turn", 20)])
        assert [(r["verdict"], r["finding"]) for r in reports(db, "findings")[0] if r["place"] == "event 11"] == [("fails", "limit")]

        # A turn that took a second, of which the thread worked 20 ms.
        def waited(working=0, waiting=0, recorder=0, unseen=0, own=0, suspended=0, engine=None, engine_own=0, limits=()):
            found(1000)
            db.execute("UPDATE turns SET cpu_ns=? WHERE id=?", (20 * MS, turn["id"]))
            db.execute("UPDATE ticks SET cpu_ns=?, suspended_ns=?, turns=? WHERE id=?", (20 * MS, suspended * MS, 2 if suspended else 1, turn["tick_id"]))
            db.execute("DELETE FROM main_thread")
            if engine:
                took, held = engine
                db.execute("UPDATE turns SET engine_ns=?, engine_cpu_ns=? WHERE id=?", (took * MS, 20 * MS, turn["id"]))
            for number, id in enumerate((turn["id"], 0), 1):
                saw(db, number, turn["start_ns"], turn["start_ns"] + 1000 * MS, tick=turn["tick_id"], turn=id,
                    working=working * MS, own_threads=own * MS, engine_own_threads=engine_own * MS, waiting=waiting * MS,
                    engine_waiting=held * MS if engine else 0, recorder=recorder * MS, suspended=suspended * MS, unseen=unseen * MS)
            (rows,) = reports(db, "findings", limits)
            return [(row["verdict"], row["finding"]) for row in rows if row["place"] == "event 1" or row["measured"] == "main thread"]

        assert waited(working=1000) == [("look", "miss")], "time in which another program ran is no work of the app"
        assert waited(working=20, waiting=980) == [("fails", "freeze")]
        assert waited(working=20, waiting=980, limits=[("event 1", "whole-turn", 40)]) == [("accepted", "freeze")]
        assert waited(working=700, recorder=300) == [("look", "miss")], "a wait for the recorder is not the app's"
        assert waited(working=700, unseen=300) == [("unsure", "freeze")]
        assert waited(working=700, waiting=200, unseen=100) == [("fails", "freeze")], "what was seen is enough"
        assert waited(working=900, unseen=100) == [("look", "miss")], "what was not seen is too little"

        # The main thread was ready, and the app's own threads had the
        # processors for all of the time, for half of it, or for none of it.
        def blamed(**seen):
            verdicts = waited(**seen)
            return verdicts, *next((r["value"], r["mostly"], r["part_ms"]) for r in reports(db, "findings")[0] if r["place"] == "event 1")

        assert blamed(working=1000, own=980) == ([("fails", "freeze")], "1000.0 ms", "the app's own threads", 980.0)
        assert blamed(working=1000, own=490) == ([("fails", "freeze")], "510.0 ms", "the app's own threads", 490.0)
        assert blamed(working=1000)[:2] == ([("look", "miss")], "20.0 ms")
        assert blamed(working=20, waiting=980) == ([("fails", "freeze")], "1000.0 ms", "waiting", 980.0)

        # The turn is held up by one of 90 ms inside it, and by a run loop
        # that suspends it. A tick with two turns has only what was seen.
        assert waited(working=930, waiting=70) == [("look", "miss")], "the turn inside took too little"
        assert waited(working=840, waiting=160) == [("fails", "freeze")], "both turns together took too long"
        assert waited(working=100, suspended=900) == [("look", "miss")], "a suspended turn is not unsure"

        # The engine worked for 20 ms, and the layout after it waited for 90.
        def measured(**seen):
            waited(**seen)
            return [(r["verdict"], r["measured"]) for r in reports(db, "findings")[0] if r["place"] == "event 1" and r["finding"] != "limit"]

        assert measured(working=910, waiting=90, engine=(110, 0)) == [("look", "whole turn")], "layout waited, and another program held up the engine"
        assert measured(working=910, waiting=90, engine=(110, 90)) == [("fails", "engine and Roc")], "the engine waited"
        assert measured(working=880, waiting=30, unseen=90, engine=(110, 0)) == [("unsure", "engine and Roc")], "what was not seen can be the engine's"
        assert measured(working=840, waiting=30, unseen=130, engine=(60, 0)) == [("unsure", "whole turn")], "a short engine does not hide a turn that may be a freeze"

        assert measured(working=1000, own=90, engine=(110, 0), engine_own=90) == [("fails", "engine and Roc")], "the app's own threads held up the engine"

        # A turn that never ended has no row of its own.
        db.execute("UPDATE metadata SET value='app_crashed' WHERE key='final_state'")
        db.execute("UPDATE main_thread SET turn_id=99999999, start_ns=9e15, end_ns=9e15+1000000000")
        count = db.execute("SELECT COUNT(*) FROM turns WHERE kind='event'").fetchone()[0]
        (rows,) = reports(db, "findings", ())
        assert [r["place"] for r in rows if r["finding"] == "stopped"] == [f"event {count + 1}"], rows
        db.execute("UPDATE metadata SET value='complete' WHERE key='final_state'")
        db.execute("DELETE FROM main_thread")
        assert not [r for r in reports(db, "findings")[0] if r["finding"] == "stopped"]

        # The rest of a turn's tick is judged on its own, and its limit covers it.
        def rest(limits=()):
            set_turn(db, turn, 6)
            db.execute("UPDATE ticks SET end_ns=start_ns+?1, cpu_ns=?1 WHERE id=?2", (1100 * MS, turn["tick_id"]))
            (rows,) = reports(db, "findings", limits)
            return [(row["verdict"], row["finding"], row["turn_id"]) for row in rows if row["measured"] == "main thread"]

        assert rest() == [("fails", "freeze", turn["id"])]
        assert rest(limit) == [("fails", "freeze", turn["id"])], "a limit covers only the measure it names"
        tick = [("event 1", "main-thread", 20)]
        assert rest(tick) == [("accepted", "freeze", turn["id"])]
        set_turn(db, turn, 6)
        assert found(300, 280, tick)[0] == ("fails", "freeze", "engine and Roc"), "a tick's limit accepts no freeze of a turn"
        assert found(300, 280, limit) == [("fails", "freeze", "engine and Roc"), ("unneeded", "limit", "whole turn")]
        # A freeze in the engine and another after it need a limit each.
        engine = [("event 1", "engine-and-roc", 50)]
        assert found(750, 450) == [("fails", "freeze", "engine and Roc"), ("fails", "freeze", "whole turn")]
        assert found(750, 450, limit) == [("fails", "freeze", "engine and Roc"), ("accepted", "freeze", "whole turn")], "a limit on the turn accepts no freeze of its engine"
        assert found(750, 450, engine) == [("fails", "freeze", "whole turn"), ("accepted", "freeze", "engine and Roc")]
        assert found(750, 450, limit + engine) == [("accepted", "freeze", "engine and Roc"), ("accepted", "freeze", "whole turn")]
        assert found(610, 450, engine) == [("accepted", "freeze", "engine and Roc")], "what is left of the turn is no freeze"
        assert [r["value"] for r in reports(db, "findings")[0] if r["measured"] == "main thread"] == [], "a turn with two rows is taken off its tick once"
        set_turn(db, turn, 6)

        # Five slow turns in a row freeze the app, though each is only a miss.
        def row_of_turns(count, milliseconds):
            db.execute("DELETE FROM turns WHERE id >= 7000000")
            set_turn(db, turn, milliseconds)
            columns = [row[1] for row in db.execute("PRAGMA table_info(turns)")]
            for number in range(1, count):
                changed = {"id": f"{7000000 + number}", "start_ns": f"start_ns+{number}", "end_ns": f"end_ns+{number}"}
                db.execute(f"INSERT INTO turns ({', '.join(columns)}) SELECT {', '.join(changed.get(c, c) for c in columns)} FROM turns WHERE id=?", (turn["id"],))
            took = count * milliseconds * MS
            db.execute("UPDATE ticks SET end_ns=start_ns+?1, cpu_ns=?1, turns=?2 WHERE id=?3", (took, count, turn["tick_id"]))
            return [(r["verdict"], r["value"]) for r in reports(db, "findings")[0] if r["measured"] == "main thread"]

        assert row_of_turns(8, 150) == [("fails", "1200.0 ms")]
        assert row_of_turns(6, 150) == [], "each of these is listed on its own"
        row_of_turns(1, 6)

        # Sixty turns of 20 ms, each too short to be seen, in one tick that was.
        def seen_tick(working=0, waiting=0, unseen=0, own=0, ran=600):
            row_of_turns(60, 20)
            db.execute("UPDATE turns SET cpu_ns=? WHERE tick_id=?", (ran * MS // 60, turn["tick_id"]))
            db.execute("UPDATE ticks SET cpu_ns=? WHERE id=?", (ran * MS, turn["tick_id"]))
            db.execute("DELETE FROM main_thread")
            saw(db, 1, turn["start_ns"], turn["start_ns"] + 1200 * MS, tick=turn["tick_id"],
                working=working * MS, own_threads=own * MS, waiting=waiting * MS, unseen=unseen * MS)
            (rows,) = reports(db, "findings", ())
            return [r["verdict"] for r in rows if r["measured"] == "main thread"]

        assert seen_tick(working=1200) == ["look"], "another program ran for half of it"
        assert seen_tick(working=600, waiting=600) == ["fails"]
        assert seen_tick(working=1200, own=600) == ["fails"], "the app's own threads ran for half of it"
        assert seen_tick(working=600, unseen=600) == ["unsure"]
        db.execute("DELETE FROM main_thread")
        row_of_turns(1, 6)

        # AppKit waits for the window server to close a window. Work is held
        # to the time of any other turn.
        def closed(milliseconds, worked, engine=0, windows=1):
            set_turn(db, turn, milliseconds, engine)
            db.execute("UPDATE turns SET cpu_ns=? WHERE id=?", (worked * MS, turn["id"]))
            db.execute("DELETE FROM main_thread")
            saw(db, 1, turn["start_ns"], turn["start_ns"] + milliseconds * MS, tick=turn["tick_id"], turn=turn["id"],
                working=worked * MS, waiting=(milliseconds - worked) * MS)
            db.execute("DELETE FROM idle_work WHERE id=8000000")
            if windows:
                db.execute("INSERT INTO idle_work SELECT 8000000, thread_id, 1, start_ns+1, 'window-close', ? FROM turns WHERE id=?", (windows, turn["id"]))
            return [(r["verdict"], r["measured"], r["value"]) for r in reports(db, "findings")[0] if r["turn_id"] == turn["id"] and r["measured"] != "main thread"]

        assert closed(800, 40) == [("look", "mount or window", "800.0 ms")], "the wait is a miss"
        assert closed(800, 200) == [("fails", "whole turn", "200.0 ms"), ("look", "mount or window", "800.0 ms")]
        assert closed(300, 140) == [("look", "mount or window", "300.0 ms")]
        assert closed(1100, 40) == [("fails", "mount or window", "1100.0 ms")]
        assert closed(300, 280, engine=270)[0][:2] == ("fails", "engine and Roc"), "a slow handler is one in this turn too"
        assert closed(90, 80) == []
        assert closed(800, 40, windows=0) == [("fails", "whole turn", "800.0 ms")], "no other turn may wait so long"
        db.execute("DELETE FROM main_thread")
        row_of_turns(1, 6)

        poll = db.execute("SELECT id, start_ns, end_ns FROM ticks WHERE kind='poll' ORDER BY start_ns DESC LIMIT 1").fetchone()
        columns = [row[1] for row in db.execute("PRAGMA table_info(ticks)")]
        turns = [row[1] for row in db.execute("PRAGMA table_info(turns)")]
        late = 7 * 10**15

        # Input waits while short ticks follow each other. waits cuts the same
        # work into that many waits, with a look at input between them.
        def waited_for(count, milliseconds=3, waits=1, kind="effect-answer", app=1.0, ran=1.0, seen=0.0, own=0.0, limits=()):
            db.execute("DELETE FROM ticks WHERE id >= 7000000")
            db.execute("DELETE FROM turns WHERE id >= 7000000")
            db.execute("DELETE FROM input_waits")
            db.execute("DELETE FROM main_thread")
            each, work = milliseconds * MS, round(milliseconds * MS * app)
            for number in range(count):
                start = late + number * each
                tick = {"id": 7000000 + number, "start_ns": start, "end_ns": start + work, "cpu_ns": round(work * ran), "suspended_ns": 0,
                        "suspended_cpu_ns": 0, "turns": 1, "kind": "'deliver'", "run_loop_id": 0}
                run = {"id": 7000000 + number, "tick_id": 7000000 + number, "start_ns": start, "end_ns": start + work, "cpu_ns": round(work * ran), "engine_ns": 0,
                       "engine_cpu_ns": 0, "kind": f"'{kind}'"}
                db.execute(f"INSERT INTO ticks ({', '.join(columns)}) SELECT {', '.join(str(tick.get(c, c)) for c in columns)} FROM ticks WHERE id=?", (turn["tick_id"],))
                db.execute(f"INSERT INTO turns ({', '.join(turns)}) SELECT {', '.join(str(run.get(c, c)) for c in turns)} FROM turns WHERE id=?", (turn["id"],))
            total = count * each // waits
            for number in range(waits):
                start = late + number * total
                db.execute("INSERT INTO input_waits VALUES (?, ?, ?, ?)", (number + 1, start, start + total, round(total * ran)))
                saw(db, number + 1, start, start + total, wait=start, working=round(total * (1 - seen)), own_threads=round(total * own), waiting=round(total * seen))
            (rows,) = reports(db, "findings", limits)
            return [(r["verdict"], r["finding"], r["place"]) for r in rows if r["measured"] == "input wait"]

        assert waited_for(400) == [("fails", "freeze", "400 effect-answer turns from effect-answer 1")]
        assert waited_for(50) == [("look", "miss", "50 effect-answer turns from effect-answer 1")]
        assert waited_for(400, waits=100) == [], "the app looked at input between them"
        assert waited_for(400, ran=0.8) == [("look", "miss", "400 effect-answer turns from effect-answer 1")], "another program ran for the rest"
        assert waited_for(400, ran=0.8, seen=0.2)[0][0] == "fails", "the app waited for the rest"
        assert waited_for(400, ran=0.8, own=0.2)[0][0] == "fails", "the app's own threads ran for the rest"
        assert waited_for(8, 150)[0][:2] == ("fails", "freeze"), "eight misses in a row are one freeze"
        assert waited_for(6, 150) == [], "each of these is listed on its own"
        assert waited_for(1, 1200) == [], "one long turn is listed on its own"
        assert waited_for(400, app=0.3)[0][2].startswith("run loop after"), "AppKit filled most of it"
        assert waited_for(100, app=0.3) == [], "AppKit alone is no miss"
        accepts = [("effect-answer 1", "main-thread", 12)]
        assert waited_for(400, limits=accepts)[0][:2] == ("fails", "freeze"), "no limit accepts an input wait"
        waited_for(0)

        # Layout that goes on without a cause: 14 passes of 72 ms each. Every
        # third can have been asked for. Then passes that wait as long.
        def loops(milliseconds, dispatched=0, count=14, measured="unasked passes", every=80, waits=0, own=0, unseen=0, other=0, looks=1):
            db.execute("DELETE FROM ticks WHERE id >= 5000000")
            db.execute("DELETE FROM input_waits")
            db.execute("DELETE FROM main_thread")
            late = 8 * 10**15
            changed = {"id": "5000000+?1", "start_ns": f"{late}+?1*{every * MS}", "end_ns": f"{late}+?1*{every * MS}+?2", "cpu_ns": f"?2-{(waits + own + unseen + other) * MS}", "dispatched": "?3"}
            for number in range(count):
                db.execute(
                    f"INSERT INTO ticks ({', '.join(columns)}) SELECT {', '.join(changed.get(column, column) for column in columns)} FROM ticks WHERE id=?4",
                    (number, milliseconds * MS, dispatched if number % 3 == 0 else 0, poll["id"]))
                each = milliseconds * MS // looks
                for look in range(looks):
                    start = late + number * every * MS + look * each
                    db.execute("INSERT INTO input_waits (start_ns, end_ns, cpu_ns) VALUES (?, ?, ?)", (start, start + each, (milliseconds - waits - own - unseen - other) * MS // looks))
                    saw(db, None, start, start + each, wait=start, working=(milliseconds - waits - unseen) * MS // looks,
                        own_threads=own * MS // looks, waiting=waits * MS // looks, unseen=unseen * MS // looks)
            return passes(measured)

        def passes(measured="unasked passes"):
            return [(r["verdict"], r["finding"]) for r in reports(db, "findings")[0] if r["measured"] == measured]

        assert loops(72) == [("fails", "freeze")]
        assert loops(40) == [("look", "miss")]
        assert loops(16) == [], "an animation draws in short passes"
        assert loops(72, dispatched=1) == [("look", "miss")]
        assert loops(72, dispatched=1, count=21) == [("fails", "freeze")], "a timer does not start the count again"
        assert loops(40, every=100, count=30) == [("fails", "freeze")], "layout without end is a freeze, also with rest"
        assert loops(72, dispatched=1, every=200) == [("look", "miss")] * 4, "the app rests, and something asks for a pass"
        assert loops(30, waits=28, every=35, count=40) == [("fails", "freeze")], "short waits add up"
        assert loops(30, waits=28, every=200, count=40) == [("fails", "freeze")], "nothing asked for these waits"
        assert loops(30, waits=28, dispatched=1, every=200, count=40) == [], "the app rests between the waits"
        assert loops(72, unseen=40, count=25) == [("unsure", "freeze")], "nobody saw whether they waited"
        # Another program has the cores, and the sampler is on time.
        assert loops(18, unseen=16, every=20, count=60) == [], "each wait is too short to be seen"
        assert loops(30, unseen=5, other=11, every=32, count=60) == [], "the end of each wait is not seen"
        assert loops(30, own=28, every=35, count=40) == [("fails", "freeze")], "the app's own threads held them up"
        assert loops(1300, count=1) == [], "its input wait reports it"
        assert loops(1300, count=1, looks=2) == [("fails", "freeze")], "it looked at input half way, so no input wait is a freeze"
        assert loops(1300, waits=1200, count=1, looks=2) == [("fails", "freeze")]
        # An input wait that is a freeze has only the part of a pass in it.
        loops(1300, count=1)
        db.execute("UPDATE input_waits SET end_ns=end_ns-?1, cpu_ns=cpu_ns-?1", (200 * MS,))
        db.execute("UPDATE main_thread SET end_ns=end_ns-?1, working_ns=working_ns-?1", (200 * MS,))
        assert passes() == [("look", "miss")], "the rest of the pass is in no input wait"
        # One wait of 1,900 ms has a turn of 1,000 ms, which is listed, and
        # five passes. Without the turn it is no freeze, so the passes count.
        assert loops(180, count=5, every=180) == [("look", "miss")]
        start = 8 * 10**15
        db.execute("DELETE FROM input_waits")
        db.execute("DELETE FROM main_thread")
        db.execute("INSERT INTO input_waits (start_ns, end_ns, cpu_ns) VALUES (?, ?, ?)", (start - 1000 * MS, start + 900 * MS, 1900 * MS))
        saw(db, None, start - 1000 * MS, start + 900 * MS, wait=start - 1000 * MS, working=1900 * MS)
        db.execute("UPDATE turns SET start_ns=? WHERE id=?", (start - 1000 * MS, turn["id"]))
        set_turn(db, {**turn, "start_ns": start - 1000 * MS}, 1000)
        assert passes("input wait") == [] and passes("whole turn")[0] == ("fails", "freeze")
        assert passes() == [("look", "miss")], "what the turn left of the wait is still there"
        db.execute("UPDATE turns SET start_ns=? WHERE id=?", (turn["start_ns"], turn["id"]))
        set_turn(db, turn, 6)
        # Drawing that an input or a turn led to counts by the pass.
        assert loops(150, dispatched=1, count=1, measured="run loop pass") == [("look", "miss")]
        assert loops(90, dispatched=1, measured="run loop pass") == [], "each pass counts by itself"
        assert loops(1300, dispatched=1, count=1, looks=2, measured="run loop pass") == [("fails", "freeze")], "no input wait has it"
        assert loops(1300, dispatched=1, count=1, measured="run loop pass") == [], "its input wait reports it"
        loops(1, count=0)

        sync = db.execute("SELECT id FROM syncs ORDER BY id LIMIT 1").fetchone()["id"]
        db.execute("INSERT INTO findings (id, sync_id, kind, op, value, per_node) VALUES (1000000, ?, 'per-node', 'attr-apply', 300, 256)", (sync,))
        (rows,) = reports(db, "findings")
        assert [(r["verdict"], r["sync_id"]) for r in rows if r["finding"] == "work"] == [("fails", sync)], rows
        db.execute("UPDATE findings SET op='size-request' WHERE id=1000000")
        db.execute("DELETE FROM size_requests WHERE sync_id=?", (sync,))
        for number, view, count in [(1, "NSTextField", 40), (2, "NSButtonCell", 260)]:
            db.execute("INSERT INTO size_requests SELECT ?, thread_id, window_id, id, end_ns, 'ui-vstack/ui-text', ?, ? FROM syncs WHERE id=?", (9000000 + number, view, count, sync))
        (row,) = [r for r in reports(db, "findings")[0] if r["finding"] == "work"]
        assert row["detail"].endswith("most asked by NSButtonCell in ui-vstack/ui-text (260)"), row["detail"]

        for family, status, expected in [("findings", "not_recorded", "complete"), ("turns", "partial", "partial: 0 omitted"), ("ticks", "unavailable", "not known")]:
            db.execute("UPDATE measurement_status SET status='complete' WHERE family IN ('findings', 'turns', 'ticks')")
            db.execute("UPDATE measurement_status SET status=? WHERE family=?", (status, family))
            (rows,) = reports(db, "findings")
            assert {row["evidence_status"] for row in rows} == {expected}, (family, rows)


def check_rises(capture, directory):
    before, after = directory / "earlier.db", directory / "later.db"
    for path in (before, after):
        comparable_capture(capture, path)
    with closing(sqlite3.connect(before)) as db:
        db.row_factory = sqlite3.Row
        db.execute("ATTACH DATABASE ? AS other", (str(after),))
        turn = first_event(db)

        def rows(place="event 1"):
            (found,) = reports(db, "rises")
            assert {row["evidence_status"] for row in found} == {"complete"}, found
            return {(row["verdict"], row["change"], row["what"]) for row in found if place in (None, row["place"])}

        def took(a, b):
            set_turn(db, turn, a, schema="main")
            set_turn(db, turn, b, schema="other")
            return rows()

        assert rows(None) == {(None, None, None)}, "a recording does not rise against its copy"
        assert took(16, 31) == set(), "a miss under twice its target can be a busy Mac"
        assert took(16, 32) == {("fails", "new miss", "whole turn")}
        assert took(20, 40) == set()
        assert took(20, 41) == {("fails", "slower", "whole turn")}
        assert took(100, 125) == {("known", "still slow", "whole turn")}
        assert took(100, 126) == set(), "a turn that is over a quarter slower is not known"
        assert took(31, 32) == set() and took(32, 32) == {("known", "still slow", "whole turn")}
        assert took(160, 160) == {("known", "still slow", "whole turn")}
        assert took(160, 161) == took(164, 164) == set(), "a freeze is never known"
        assert took(121, 319) == {("fails", "slower", "whole turn")}
        assert took(200, 160) == {("known", "still slow", "whole turn")}
        assert took(200, 161) == set(), "a shorter freeze is still a freeze"
        for schema in ("main", "other"):
            db.execute(f"INSERT INTO {schema}.idle_work SELECT 8000000, thread_id, 1, start_ns+1, 'window-close', 1 FROM {schema}.turns WHERE id=?", (turn["id"],))
        assert took(16, 32) == {("fails", "new miss", "whole turn")}, "work to close a window rises as in any turn"
        db.execute("UPDATE other.turns SET cpu_ns=? WHERE id=?", (6 * MS, turn["id"]))
        db.execute("DELETE FROM main.idle_work WHERE id=8000000")
        db.execute("DELETE FROM other.idle_work WHERE id=8000000")
        took(6, 6)

        def counted(a, b, column="alloc_calls"):
            db.execute(f"UPDATE main.turns SET {column}=? WHERE id=?", (a, turn["id"]))
            db.execute(f"UPDATE other.turns SET {column}=? WHERE id=?", (b, turn["id"]))
            return rows()

        assert counted(100, 110) == set()
        assert counted(100, 111) == {("fails", "more work", "allocations")}
        assert counted(4, 13) == set(), "a few allocations more do not matter"
        assert counted(4, 14) == {("fails", "more work", "allocations")}
        assert counted(4, 4) == set()
        assert counted(100, 200, "command_bytes") == {("fails", "more work", "command-bytes")}
        counted(0, 0, "command_bytes")
        # The same number of allocations can each hold more.
        assert counted(20000, 22000, "alloc_bytes") == set()
        assert counted(20000, 22001, "alloc_bytes") == {("fails", "more work", "allocated-bytes")}
        assert counted(100, 1123, "alloc_bytes") == set(), "less than ten usual allocations"
        assert counted(100, 1124, "alloc_bytes") == {("fails", "more work", "allocated-bytes")}
        counted(0, 0, "alloc_bytes")

        # An operation the earlier recording counted and never saw is new
        # work. One it did not count is named, and is no rise.
        (update,) = db.execute("SELECT id FROM main.syncs WHERE tick_id=? ORDER BY id LIMIT 1", (turn["tick_id"],)).fetchone()
        times = db.execute("SELECT start_ns, end_ns FROM main.syncs WHERE id=?", (update,)).fetchone()
        for schema in ("main", "other"):
            db.execute(f"UPDATE {schema}.syncs SET start_ns=?, end_ns=? WHERE id=?", (turn["start_ns"], turn["start_ns"] + 1, update))
        listed = db.execute("SELECT value FROM main.metadata WHERE key='work_counters'").fetchone()[0].split(",")
        assert {"list-reload", "view-measure"} <= set(listed), listed
        db.execute("DELETE FROM main.sync_work WHERE op IN ('list-reload', 'view-measure')")
        db.execute("DELETE FROM other.sync_work WHERE op IN ('list-reload', 'view-measure')")
        assert rows(None) == {(None, None, None)}
        db.executemany("INSERT INTO other.sync_work (sync_id, op, count) VALUES (?, ?, 7)", [(update, "list-reload"), (update, "view-measure")])
        reload, measure = ("fails", "more work", "list-reload"), ("fails", "more work", "view-measure")

        def left_out(names):
            row = {row["stat"]: row for row in reports(db, "compare")[1]}["sync_work"]
            assert ("left out" in row["evidence_reason"]) == bool(names) and names in row["evidence_reason"], row
            return row["change"]

        assert rows(None) == {reload, measure}, "a counter that both recordings name rises from zero"
        assert left_out("") == 7
        db.execute("UPDATE main.metadata SET value=? WHERE key='work_counters'", (",".join(name for name in listed if name != "view-measure"),))
        assert rows(None) == {reload, ("look", "other counters", "view-measure (not recorded before)")}
        assert left_out("view-measure (not recorded before)") == 7
        db.execute("UPDATE main.metadata SET value=? WHERE key='work_counters'", (",".join(listed),))
        for schema in ("main", "other"):
            db.execute(f"DELETE FROM {schema}.sync_work WHERE op IN ('list-reload', 'view-measure')")
            db.execute(f"UPDATE {schema}.syncs SET start_ns=?, end_ns=? WHERE id=?", (*times, update))

        # The event asks for two effects of one kind and one of another.
        answers = [row["id"] for row in db.execute("SELECT id FROM main.turns WHERE kind='event' ORDER BY start_ns, id LIMIT 3 OFFSET 1")]
        assert len(answers) == 3, "Counter must have recorded four events"
        for schema in ("main", "other"):
            db.execute(f"DELETE FROM {schema}.effects")
            for effect, (answer, kind) in enumerate(zip(answers, (11, 13, 13))):
                db.execute(f"UPDATE {schema}.turns SET kind='effect-answer', alloc_calls=100, effect_id=? WHERE id=?", (1000000 + effect, answer))
                db.execute(
                    f"INSERT INTO {schema}.effects (thread_id, effect_id, request, kind, event, ts_ns, bytes, turn_id) "
                    f"SELECT thread_id, ?, ?, ?, 'requested', start_ns + ?, 0, id FROM {schema}.turns WHERE id=?",
                    (1000000 + effect, 1000000 + effect, kind, effect, turn["id"]),
                )

        def answered(*calls):
            for answer, count in zip(answers, calls):
                db.execute("UPDATE other.turns SET alloc_calls=? WHERE id=?", (count, answer))
            return {(row["verdict"], row["change"], row["place"]) for row in reports(db, "rises")[0]} - {(None, None, None)}

        def arrive(*effects):
            for answer, effect in zip(answers, effects):
                db.execute("UPDATE other.turns SET effect_id=? WHERE id=?", (1000000 + effect, answer))

        def rose(place):
            return ("fails", "more work", place)

        assert answered(100, 150, 50) == {rose("effect-answer 2")}, "each answer has its own count"
        order = ("look", "other order", "effect answers")
        arrive(1, 0, 2)
        assert answered(100, 100, 100) == {order}
        assert answered(150, 100, 100) == {order}, "another order can change an answer's work"
        assert answered(300, 100, 100) == {order, rose("effect-answer 1 (before, effect-answer 2)")}
        assert answered(120, 120, 120) == {order, rose("the middle effect-answer")}, "work that every answer gained fails in any order"

        def copied(*sizes):
            for answer, before_bytes, after_bytes in zip(answers, (10000, 20000, 60000), sizes):
                db.execute("UPDATE main.turns SET alloc_bytes=? WHERE id=?", (before_bytes, answer))
                db.execute("UPDATE other.turns SET alloc_bytes=? WHERE id=?", (after_bytes, answer))
            return answered(100, 100, 100) - {order}

        assert copied(10000, 40000, 70000) == set(), "another order changes how much the answers copy"
        assert copied(10000, 20000, 140000) == set(), "one answer can copy what all share"
        assert copied(14000, 24000, 64000) == {rose("all effect-answers")}, "every answer copied more"
        assert copied(10000, 20000, 160000) == {rose("all effect-answers")}, "the answers copied more than twice as much"
        for schema in ("main", "other"):
            db.execute(f"UPDATE {schema}.turns SET alloc_bytes=0")
        # The effects of two kinds change places and take their work with them.
        db.execute("UPDATE main.turns SET alloc_calls=700 WHERE id=?", (answers[0],))
        assert answered(100, 700, 100) == {order}
        db.execute("UPDATE main.turns SET alloc_calls=100")
        answered(100, 100, 100)
        for answer, before_ms, after_ms in ((answers[0], 40, 2), (answers[1], 2, 40)):
            slow = db.execute("SELECT id, tick_id, start_ns FROM main.turns WHERE id=?", (answer,)).fetchone()
            set_turn(db, slow, before_ms, schema="main")
            set_turn(db, slow, after_ms, schema="other")
        found = {(verdict, change) for verdict, change, _ in answered(100, 100, 100)}
        assert found == {order[:2], ("known", "still slow")}, found
        arrive(0, 1, 2)
        assert ("fails", "new miss", "effect-answer 2") in answered(100, 100, 100), "the same request became slow"

        db.execute("UPDATE other.measurement_status SET status='partial', omitted_events=2 WHERE family='alloc_totals'")
        (found,) = reports(db, "rises")
        assert {row["evidence_status"] for row in found} == {"partial: 2 omitted"}, found
        assert "after alloc_totals=partial" in found[0]["evidence_reason"], found
        db.execute("UPDATE other.measurement_status SET status='complete' WHERE family='alloc_totals'")
        db.execute("DELETE FROM other.turns WHERE id=?", (turn["id"],))
        assert {(verdict, change) for verdict, change, _ in rows(None)} == {("not comparable", None)}


def check_query_growth(capture, directory):
    """Both reports take work in proportion to the turns, as every step of an app should."""
    path = directory / "many.db"

    def steps(turns, name, one_tick):
        path.unlink(missing_ok=True)
        comparable_capture(capture, path)
        with closing(sqlite3.connect(path)) as db:
            db.row_factory = sqlite3.Row
            tick = first_event(db)["tick_id"]
            db.execute("DELETE FROM findings")
            columns = {table: [row[1] for row in db.execute(f"PRAGMA table_info({table})")] for table in ("turns", "syncs", "ticks")}

            def copies(table, source, changes):
                values = ", ".join(changes.get(column, column) for column in columns[table])
                db.execute(
                    f"WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < ?) "
                    f"INSERT INTO {table} ({', '.join(columns[table])}) SELECT {values} FROM {table}, n WHERE id=?",
                    (turns, source),
                )

            # Every turn is slow and has an update. Input waits for every pass. The turns
            # share one tick, or each has a slow tick of its own.
            start = f"{1000 * MS}*i"
            owner = str(tick) if one_tick else "2000000+i"
            if not one_tick:
                copies("ticks", tick, {"id": owner, "start_ns": start, "end_ns": f"{start}+{200 * MS}", "cpu_ns": f"{200 * MS}"})
            # Every second turn of a comparison answers the one before it.
            answer = {} if name == "findings" else {
                "kind": "CASE i % 2 WHEN 0 THEN 'effect-answer' ELSE kind END", "effect_id": "CASE i % 2 WHEN 0 THEN 3000000+i ELSE 0 END",
            }
            copies("turns", first_event(db)["id"], {"id": "1000000+i", "tick_id": owner, "start_ns": start, "end_ns": f"{start}+{20 * MS}", "cpu_ns": f"{20 * MS}", "engine_ns": "0", **answer})
            if answer:
                db.execute(
                    "INSERT INTO effects (thread_id, effect_id, request, kind, event, ts_ns, bytes, turn_id) "
                    "SELECT thread_id, 2000001+id, 2000001+id, 8, 'requested', start_ns, 0, id FROM turns WHERE id > 1000000 AND kind='event'"
                )
            sync = db.execute("SELECT id FROM syncs ORDER BY id DESC LIMIT 1").fetchone()["id"]
            copies("syncs", sync, {"id": "1000000+i", "tick_id": owner, "start_ns": f"{start}+1", "end_ns": f"{start}+2"})
            poll = db.execute("SELECT id FROM ticks WHERE kind='poll' LIMIT 1").fetchone()["id"]
            copies("ticks", poll, {"id": "1000000+i", "start_ns": f"{2000 * MS}*i", "end_ns": f"{2000 * MS}*i+{1500 * MS}", "cpu_ns": f"{1500 * MS}"})
            db.execute("INSERT INTO input_waits (id, start_ns, end_ns, cpu_ns) SELECT id+4000000, start_ns, end_ns, cpu_ns FROM ticks WHERE kind='poll' AND id > 1000000")
            db.execute("INSERT INTO findings (sync_id, kind, op, value, per_node) SELECT id, 'per-node', 'attr-apply', 300, 256 FROM syncs")
            db.commit()
            db.execute("ATTACH DATABASE ? AS other", (str(path),))
            if name == "growth":
                # Every tenth turn has a step of its own.
                db.execute("DELETE FROM spec_steps")
                db.execute("INSERT INTO spec_steps SELECT id, 'a@1.scm', 'a', '(click)', id, 1, start_ns, end_ns, 1, '(expect-growth constant)', NULL "
                           "FROM turns WHERE id > 1000000 AND id % 10 = 0")
                db.commit()
                for other in ("medium", "large"):
                    db.execute(f"ATTACH DATABASE ? AS {other}", (str(path),))
            count = 0

            def tick_of_work():
                nonlocal count
                count += 1

            db.set_progress_handler(tick_of_work, 100)
            (rows,) = reports(db, name)
            db.set_progress_handler(None, 0)
            if name == "findings":
                assert len(rows) >= 3 * turns, (turns, len(rows))
            return count

    for name in ("findings", "rises", "growth"):
        for one_tick in (True, False):
            small, large = steps(1000, name, one_tick), steps(4000, name, one_tick)
            assert large < 5 * small, f"{name}.sql took {small} units of work for 1,000 turns and {large} for 4,000, in one tick: {one_tick}"


def check_query_planning(capture, directory):
    """Every report is planned in proportion to its length. SQLite plans a CTE again at every use."""
    path = directory / "planned.db"
    comparable_capture(capture, path)
    with closing(sqlite3.connect(path)) as db:
        db.row_factory = sqlite3.Row
        for other in ("other", "medium", "large"):
            db.execute(f"ATTACH DATABASE ? AS {other}", (str(path),))
        for query in sorted(Path("observatory/queries").glob("*.sql")):
            if query.stem == "targets":
                continue
            asked = 0

            def allow(*_):
                nonlocal asked
                asked += 1
                return sqlite3.SQLITE_OK

            # SQLite asks once for each column that the planner reads.
            db.set_authorizer(allow)
            reports(db, query.stem)
            db.set_authorizer(None)
            words = len(re.findall(r"\w+", re.sub(r"--.*", "", query.read_text(encoding="utf-8"))))
            assert asked < 10 * words, f"SQLite read {asked} columns to plan the {words} words of {query}. Make a part that is used more than once a temporary table."


def check_worker_capture(path):
    """Work on another thread is not the page's, and each answer is compared with its own."""
    with TemporaryDirectory(dir="build") as tmp, closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as source:
        later = Path(tmp) / "later.db"
        with closing(sqlite3.connect(later)) as db:
            source.backup(db)
            db.row_factory = sqlite3.Row
            jobs = db.execute("SELECT COUNT(*) FROM worker_jobs AS j JOIN threads AS t ON t.id=j.thread_id WHERE t.role='worker'").fetchone()[0]
            assert jobs > 0, "the capture must have worker jobs"
            earlier = [row["place"] for row in reports(db, "findings")[0]]
            db.execute("UPDATE worker_jobs SET ended_ns=started_ns+?, run_ns=?", (5000 * MS, 5000 * MS))
            db.commit()
            assert [row["place"] for row in reports(db, "findings")[0]] == earlier, "a long job is no freeze"
        source.row_factory = sqlite3.Row
        source.execute("ATTACH DATABASE ? AS other", (later.as_uri(),))

        def rises():
            (found,) = reports(source, "rises")
            assert {row["evidence_status"] for row in found} == {"complete"}, found
            return {(row["verdict"], row["change"], row["place"]) for row in found} - {(None, None, None)}

        assert not {row for row in rises() if row[0] == "fails"}
        with closing(sqlite3.connect(later)) as db:
            (turn,) = db.execute("SELECT id FROM turns WHERE kind='effect-answer' ORDER BY start_ns, id LIMIT 1").fetchone()
            db.execute("UPDATE turns SET alloc_calls=100000 WHERE id=?", (turn,))
            db.commit()
            task = db.execute("SELECT task FROM worker_jobs WHERE outcome='ok' ORDER BY id LIMIT 1").fetchone()
            assert task, "the capture must have a job that ended well"
            (task,) = task
        assert ("fails", "more work", "effect-answer 1") in rises()

        def job(sql):
            with closing(sqlite3.connect(later)) as db:
                source.backup(db)
                db.execute(sql, (task,))
                db.commit()
            return {row for row in rises() if row[0] != "known" and row[1] != "other order"}

        place = f"jobs of {task}"
        one = "(SELECT MIN(id) FROM worker_jobs WHERE task=? AND outcome='ok')"
        assert job(f"UPDATE worker_jobs SET alloc_calls=alloc_calls+100000 WHERE id={one}") == {("fails", "more work", place)}
        assert job(f"UPDATE worker_jobs SET outcome='cancelled', cancel_requested_ns=1, cancel_done_ns=2 WHERE id={one}") <= {("look", "other jobs", place)}
        assert job(f"DELETE FROM worker_jobs WHERE id={one}") == {("look", "other jobs", place)}
        assert job("UPDATE worker_jobs SET alloc_calls=alloc_calls*1000+100000 WHERE task=? AND outcome<>'ok'") == set()


def check_comparison(capture, directory):
    before, after = directory / "before.db", directory / "after.db"
    controlled_capture(capture, before, 6000, "not_recorded")
    controlled_capture(capture, after, 14000, "complete")
    with closing(sqlite3.connect(after)) as measured:
        measured.row_factory = sqlite3.Row
        check_turns(measured, True)
        check_mounts(measured, True)
    with closing(sqlite3.connect(before)) as db:
        db.row_factory = sqlite3.Row
        check_turns(db, False)
        check_mounts(db, False)
        db.execute("ATTACH DATABASE ? AS other", (str(after),))
        distributions, totals, *_ = reports(db, "compare")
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


def check_growth(capture, directory):
    """Costs of known growth, at three sizes of one spec."""
    def sized(*counts):
        return dict(zip((100, 400, 1600), counts)).get

    steps = [
        ("constant", {"attr-apply": lambda n: 5, "view-create": lambda n: n, "refresh": lambda n: n // 800,
                      "arrange": lambda n: 40 if n == 1600 else 0}),
        # The fixed cost outweighs the quadratic part at the smaller sizes.
        ("linear", {"attr-apply": lambda n: 5000 + 3 * n, "view-create": lambda n: 5000 + n * n // 100,
                    "arrange": lambda n: 400 if n == 1600 else 0}),
        ("constant", {"attr-apply": lambda n: 7}),
        # A small cost an item under a large fixed one, whose first rise is small.
        ("constant", {"attr-apply": lambda n: 2000 + n // 50}),
        # Growth between two sizes only, up to the largest or the middle one.
        ("constant", {"attr-apply": lambda n: 12 if n == 1600 else 0, "view-create": lambda n: 8 if n == 1600 else 0,
                      "arrange": lambda n: 900 if n == 400 else 10, "refresh": lambda n: 100 if n == 100 else 104}),
        ("linear", {"attr-apply": lambda n: 90 * n if n == 400 else n, "view-create": lambda n: n if n == 400 else n // 2,
                    "refresh": sized(0, 0, 5000)}),
        # A count that levels off is judged by its first rise, and one more or
        # one less at the largest size changes nothing.
        ("linear", {"attr-apply": sized(16, 1000, 999), "view-create": sized(16, 1000, 1001), "arrange": sized(16, 1000, 2000),
                    "refresh": sized(10, 60, 59), "layout-pass": sized(10, 60, 60), "size-request": sized(16, 256, 4096),
                    # Work that starts only at the middle size needs other sizes.
                    "list-reload": sized(0, 100, 100),
                    # One less of a count in proportion is still in proportion.
                    "constraint-pass": sized(20, 320, 1520), "display-forced": sized(20, 320, 1519), "fitting-size": sized(5, 305, 1504)}),
        # The smallest size does not fill the window.
        ("constant", {"attr-apply": sized(16, 24, 24), "view-create": sized(100, 124, 124), "arrange": sized(16, 24, 23),
                      "refresh": sized(16000, 24000, 24040), "layout-pass": sized(16, 24, 36), "size-request": sized(10, 900, 900),
                      "list-reload": sized(16, 24, 12), "constraint-pass": sized(100, 700, 700), "fitting-size": sized(100, 400, 400)}),
        # A buffer that takes its next size is no growth, also in a level count,
        # and a small quadratic is. The bytes of a payload are exact.
        ("linear", {"allocated-bytes": sized(3000, 3000, 3128), "job-allocated-bytes": lambda n: n * n // 1000, "payload-bytes": sized(40, 40, 168)}),
        ("constant", {"allocated-bytes": sized(3000, 3000, 3128), "job-allocated-bytes": lambda n: 20000 + 8 * n}),
    ]
    paths = {}
    for n in (100, 400, 1600):
        paths[n] = str(directory / f"growth-{n}.db")
        with closing(sqlite3.connect(paths[n])) as db:
            capture.backup(db)
            for table in ("spec_step_work", "spec_step_spans", "spec_steps"):
                db.execute(f"DELETE FROM {table}")
            db.execute("UPDATE measurement_status SET status='complete' "
                       "WHERE family IN ('turns','effects','spec_steps','spec_step_work','spec_rules')")
            for step, (declared, counts) in enumerate(steps, 1):
                db.execute("INSERT INTO spec_steps VALUES (?,?,'list','(click)',?,1,-2,-1,1,?,NULL)",
                           (step, f"tests/specs/list@{n}.scm", step, f"(expect-growth {declared})"))
                db.executemany("INSERT INTO spec_step_work VALUES (?,?,?)",
                               [(step, name, count(n)) for name, count in counts.items() if count(n)])
            # Two steps later, a job that ended before the second at one size
            # only. The page took its answer in the second at every size. Another
            # has no answer and ended in the second.
            for step, start in ((11, 10), (12, 30)):
                db.execute("INSERT INTO spec_steps VALUES (?,?,'list','(click)',?,1,?,?,1,'(expect-growth linear)',NULL)",
                           (step, f"tests/specs/list@{n}.scm", step, start, start + 10))
            columns = [row[1] for row in db.execute("PRAGMA table_info(worker_jobs)")]
            for counted in ({"id": -7, "outcome": "'ok'", "ended_ns": 15 if n == 400 else 32, "alloc_calls": n},
                            {"id": -8, "outcome": "'cancelled'", "ended_ns": 33, "alloc_bytes": 1000 * n}):
                job = {"task": "'list'", "wait": "'none'", "released_by": "'owner'", **counted}
                db.execute(f"INSERT INTO worker_jobs ({', '.join(columns)}) SELECT {', '.join(str(job.get(column, 0)) for column in columns)}")
            db.execute("INSERT INTO effects (thread_id, effect_id, request, kind, event, ts_ns, bytes, turn_id) VALUES (0,1,-7,8,'delivered',35,0,0)")
            db.commit()

    lower_to = {}

    def judge(small, medium, large, limits=(), most_for_each=()):
        with closing(sqlite3.connect(paths[large])) as db:
            db.execute("DELETE FROM spec_rules")
            db.executemany("INSERT INTO spec_rules (rule, place, measure, most, fix) VALUES ('limit', ?, ?, ?, 'a.md')", limits)
            db.executemany("INSERT INTO spec_rules (rule, place, measure, most, fix) VALUES ('most-for-each', ?, ?, ?, '')", most_for_each)
            db.commit()
        with closing(sqlite3.connect(paths[small])) as db:
            db.row_factory = sqlite3.Row
            db.execute("ATTACH DATABASE ? AS medium", (paths[medium],))
            db.execute("ATTACH DATABASE ? AS large", (paths[large],))
            (rows,) = reports(db, "growth")
            lower_to.clear()
            lower_to.update({(row["step"], row["count"]): (row["ceiling"], row["lower_to"]) for row in rows if row["lower_to"]})
            return {(row["step"], row["count"]): (row["verdict"], row["growth"]) for row in rows}

    found = judge(100, 400, 1600)
    assert found == {
        (1, "view-create"): ("grows", 1), (1, "arrange"): ("grows", 1.16), (1, "refresh"): ("ok", 0),
        (2, "view-create"): ("superlinear", 2), (2, "arrange"): ("superlinear", 2.82), (2, "attr-apply"): ("ok", 1),
        (3, None): ("ok", None), (4, "attr-apply"): ("grows", 0.79),
        (5, "attr-apply"): ("grows", 0.29), (5, "view-create"): ("ok", 0), (5, "arrange"): ("grows", 3.25),
        (5, "refresh"): ("ok", 0), (6, "attr-apply"): ("superlinear", 4.25), (6, "view-create"): ("ok", 1.5), (6, "refresh"): ("superlinear", 4.64),
        (7, "attr-apply"): ("superlinear", 2.98), (7, "view-create"): ("superlinear", 2.98), (7, "arrange"): ("superlinear", 2.98),
        (7, "refresh"): ("ok", 1.29), (7, "layout-pass"): ("ok", 1.29), (7, "size-request"): ("superlinear", 2),
        (7, "list-reload"): ("superlinear", 1.82), (7, "constraint-pass"): ("ok", 1), (7, "display-forced"): ("ok", 1), (7, "fitting-size"): ("ok", 1),
        (8, "attr-apply"): ("ok", 0.29), (8, "view-create"): ("ok", 0.16), (8, "arrange"): ("ok", 0.29), (8, "refresh"): ("ok", 0.29),
        (8, "constraint-pass"): ("grows", 1.4), (8, "fitting-size"): ("ok", 1),
        (9, "allocated-bytes"): ("ok", 0), (9, "job-allocated-bytes"): ("superlinear", 1.82), (9, "payload-bytes"): ("superlinear", 2),
        (10, "allocated-bytes"): ("ok", 0), (10, "job-allocated-bytes"): ("grows", 1),
        (11, None): ("no work", None), (12, "job-allocations"): ("ok", 1), (12, "job-allocated-bytes"): ("ok", 1),
        (8, "layout-pass"): ("grows", 0.29), (8, "size-request"): ("grows", 3.25), (8, "list-reload"): ("grows", 0.29),
    }, found
    limits = [("growth 1", "view-create", 1), ("growth 2", "view-create", 1.9), ("growth 2", "attr-apply", 1.2),
              ("growth 2", "arrange", 3), ("growth 4", "attr-apply", 1), ("growth 7", "list-reload", 2.1),
              ("growth 9", "arrange", 1), ("event 1", "whole-turn", 40)]
    limited = judge(100, 400, 1600, limits)
    assert {key: verdict for key, (verdict, _) in limited.items() if found.get(key, ("",))[0] != verdict} == {
        (1, "view-create"): "accepted", (2, "arrange"): "accepted", (4, "attr-apply"): "loose",
        (7, "list-reload"): "loose", (9, "arrange"): "unneeded"}, limited
    assert lower_to == {(4, "attr-apply"): (1, 0.9), (7, "list-reload"): (2.1, 1.9)}, lower_to
    assert (2, "view-create") in limited and limited[2, "view-create"][0] == "superlinear", "it grows faster than its ceiling"
    # A count with a limit of its own is judged by that alone, and at every size. In a
    # constant step the limit is the same at each: 12 is the most of
    # growth 5. In a linear one 5100 is 51 for each of 100, and 160 is far less for each
    # of 1600.
    # A count can be 0 at the smaller sizes, or never move.
    late = judge(100, 400, 1600, (), [("growth 2", "arrange", 1), ("growth 6", "refresh", 3), ("growth 2", "refresh", 1)])
    assert (late[2, "arrange"], late[6, "refresh"], late[2, "refresh"]) == (("ok", 2.82), ("over", 4.64), ("unneeded", None)), late
    given = [("growth 2", "view-create", 51), ("growth 5", "attr-apply", 12), ("growth 7", "layout-pass", 1), ("growth 7", "attr-apply", 2)]
    bounded = judge(100, 400, 1600, (), given)
    assert {key: verdict for key, (verdict, _) in bounded.items() if found[key][0] != verdict} == {
        (2, "view-create"): "ok", (5, "attr-apply"): "ok", (7, "attr-apply"): "over"}, bounded
    assert judge(100, 400, 1600, (), [("growth 2", "view-create", 50)])[2, "view-create"] == ("over", 2)
    assert judge(100, 400, 1600, (), [("growth 5", "attr-apply", 11)])[5, "attr-apply"] == ("over", 0.29)
    # A step that did nothing at one size says nothing about its cost.
    with closing(sqlite3.connect(paths[100])) as db:
        db.execute("DELETE FROM spec_step_work WHERE step_id=3")
        db.commit()
    assert judge(100, 400, 1600)[3, None] == ("no work", None)
    assert [verdict for (step, _), verdict in judge(100, 400, 1600, (), [("growth 3", "attr-apply", 9)]).items() if step == 3] == [("no work", None)]
    assert {verdict for verdict, _ in judge(100, 100, 1600).values()} == {"not comparable"}
    with closing(sqlite3.connect(paths[400])) as db:
        db.execute("UPDATE measurement_status SET status='partial' WHERE family='turns'")
        db.commit()
    assert {verdict for verdict, _ in judge(100, 400, 1600).values()} == {"not comparable"}


if __name__ == "__main__":
    if sys.argv[1] == "--workers":
        check_worker_capture(Path(sys.argv[2]).resolve())
        print("Findings and rises keep worker jobs apart from the page.")
        sys.exit()
    capture = Path(sys.argv[1]).resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(capture, uri=True)) as db, TemporaryDirectory(dir="build") as tmp:
        db.row_factory = sqlite3.Row
        check_capture(db)
        check_sync_paint(db)
        check_run_loop(db)
        check_frames(db)
        check_allocations(db)
        check_findings(db, Path(tmp))
        check_rises(db, Path(tmp))
        check_query_growth(db, Path(tmp))
        check_query_planning(db, Path(tmp))
        check_mount_owners(db, Path(tmp) / "mounts.db")
        check_comparison(db, Path(tmp))
        check_old_spec_steps(db, Path(tmp))
        check_growth(db, Path(tmp))
    print("Observatory phase timings, measurement evidence and comparison values passed.")
