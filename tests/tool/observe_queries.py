"""Check report values with Counter's driven capture and controlled comparisons."""
from contextlib import closing
from pathlib import Path
import sqlite3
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


def check_sync_paint(capture):
    # macOS paints on its display link. Windows measures paint within a sync.
    with closing(sqlite3.connect(":memory:")) as db:
        capture.backup(db)
        db.row_factory = sqlite3.Row
        overview, _, slow, _ = reports(db, "syncs")
        assert slow and overview, "Counter must have recorded syncs"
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


def check_capture(db):
    check_effect_reuse(db)
    check_resources(db)
    expected = {
        row["id"]: (row["apply_ms"], row["host_other_ms"])
        for row in db.execute(
            "SELECT id, ROUND(apply_ns / 1000000.0, 2) apply_ms, "
            "ROUND(MAX(end_ns - start_ns - turn_ns - apply_ns - sync_ns, 0) / 1000000.0, 2) host_other_ms "
            "FROM ticks ORDER BY end_ns - start_ns DESC, id LIMIT 20"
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
    assert paint["evidence_status"] == "not known" and paint["count"] is None, paint
    assert "paint timings were not recorded" in paint["evidence_reason"], paint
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
        db.execute("UPDATE ticks SET end_ns = start_ns + ?", (duration,))
        db.execute("UPDATE turns SET end_ns = start_ns + ?, alloc_bytes = 512, alloc_calls = 4", (duration,))
        db.execute(
            "UPDATE measurement_status SET status = ?, reason = '' WHERE family = 'alloc_totals'",
            (allocation_status,),
        )
        db.execute("UPDATE measurement_status SET status = 'not_recorded' WHERE family = 'sync_work'")
        db.commit()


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


if __name__ == "__main__":
    capture = Path(sys.argv[1]).resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(capture, uri=True)) as db, TemporaryDirectory(dir="build") as tmp:
        db.row_factory = sqlite3.Row
        check_capture(db)
        check_sync_paint(db)
        check_comparison(db, Path(tmp))
    print("Observatory phase timings, measurement evidence and comparison values passed.")
