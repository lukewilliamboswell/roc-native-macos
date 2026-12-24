"""Check the host's one recorder switch and one set of timing points."""

import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile


FORBIDDEN = re.compile(r"ROC_OBSERVE_|--host-observe-|\bBench\s*\.\s*now\b")
# Check the reads themselves. Subtraction can follow on another line or
# happen in a caller, well away from the wall-clock read.
WALL_TIME = re.compile(r"\b(?:Date|NSDate|CFAbsoluteTimeGetCurrent)\b|\.\s*timeIntervalSince\w*\b")
WALL_TIMESTAMPS = {
    "host/app/Boot.swift": {
        "let nowMs = now ?? Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))",
        "Int32(tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(ms) / 1000)) / 60)",
        "var cursor = Date(timeIntervalSince1970: Double(fromMs) / 1000)",
        "guard let ms = Int64(exactly: (next.timeIntervalSince1970 * 1000).rounded(.down)), ms <= untilMs else { break }",
    },
    "host/effects/TimerService.swift": {
        "let timestamp = Int64(Date().timeIntervalSince1970 * 1000)",
    },
    # A notification comes at a time of the person's clock.
    "host/notifications/NotificationMoment.swift": {
        "Date().timeIntervalSince1970",
        "zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(instant)))",
    },
    # AppKit gives this override its own deadline, which passes through.
    "host/app/Main.swift": {
        "override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode,",
    },
    # A port takes an absolute deadline. One in the past means not to wait.
    "host/core/MainActorHop.swift": {
        "guard port.send(before: Date(timeIntervalSince1970: 0), components: nil, from: nil, reserved: 0) else {",
    },
    # AppKit's event queue and run-loop wait take an absolute deadline.
    "host/tests/RunLoopPassesModelTests.swift": {
        "let event = NSApp.nextEvent(matching: .leftMouseDragged, until: Date().addingTimeInterval(1),",
    },
    # A job's wall clock is compared with the Mac's.
    "host/tests/WorkerWaitTests.swift": {
        "let now = Int64(Date().timeIntervalSince1970 * 1000)",
    },
    "host/observe/ObserveOutput.swift": {
        "let utc = Int64(Date().timeIntervalSince1970 * 1000)",
    },
    # macOS gives the start of a process in wall time only.
    "host/observe/LaunchSpans.swift": {
        "let ago = Date().timeIntervalSince1970 - started",
    },
}
# NSDatePicker's interface uses Date values to represent zone-less fields.
# Permit the exact fixed-epoch conversions without permitting wall-clock reads.
CIVIL_PICKER_DATES = {
    "host/elements/Pickers.swift": {
        "static func date(_ day: Int64) -> Date {",
        "Date(timeIntervalSince1970: Double(day * secondsPerDay))",
        "static func day(at date: Date) -> Int64 {",
        "Int64((date.timeIntervalSince1970 / Double(secondsPerDay)).rounded(.down))",
        "static func timeOfDay(_ date: Date, includeSeconds: Bool) -> Int64 {",
        "let seconds = Int64(date.timeIntervalSince1970.rounded(.down)) % secondsPerDay",
        "let value: Date",
        "func anchoredTime(_ seconds: Int64) -> Date {",
        "Date(timeIntervalSince1970: Double(showsSeconds ? seconds : seconds - seconds % 60))",
        "func date(_ attrs: [String: String], _ value: String?) -> Date {",
        "func text(_ attrs: [String: String], _ date: Date) -> String {",
        "init(_ date: Date, in calendar: NSCalendar) {",
        "func date(in calendar: NSCalendar) -> Date? {",
        "func date(byAdding unit: Unit, value: Int, to date: Date) -> Date? { self.date(byAdding: unit, value: value, to: date, options: []) }",
        "func days(inMonthOf date: Date) -> Int { range(of: .day, in: .month, for: date).length }",
    },
    "host/driver/Accessibility.swift": {
        "if let cell, let date = value as? Date {",
    },
    "host/tests/DatePickerModelTests.swift": {
        'try check(PickerWire.day(at: Date(timeIntervalSince1970: -0.25)) == -1, "A pre-1970 edit rounded toward zero.")',
        "run.picker.dateValue = Date(timeIntervalSince1970: -57.5)",
    },
}
DEADLINE_TESTS = {
    "host/tests/AudioAnalysisTests.swift",
    "host/tests/Case.swift",
    "host/tests/MainActorOrderTests.swift",
    "host/tests/ObserveAllocationTests.swift",
    "host/tests/PendingModelTests.swift",
    "host/tests/RunLoopPassesModelTests.swift",
    "host/tests/SpecRecordingTests.swift",
}
TEST_DEADLINE = re.compile(
    r"let (?:end|deadline) = Date(?:\(\)\.addingTimeInterval\(\d+\)|\(timeIntervalSinceNow: \d+\))"
    r"|while [\w .!&=>(),]+ Date\(\) < (?:end|deadline) \{(?: Thread\.sleep\(forTimeInterval: 0\.001\) \})?"
    r"|_ = RunLoop\.main\.run\(mode: \.default, before: Date\(\)\.addingTimeInterval\(0\.\d+\)\)"
)


def source_problems(path, source):
    for match in FORBIDDEN.finditer(source):
        line = source.count("\n", 0, match.start()) + 1
        yield f"{path}:{line} uses {match.group()!r}."
    for line, text in enumerate(source.splitlines(), 1):
        if match := WALL_TIME.search(text):
            statement = text.strip()
            if statement in WALL_TIMESTAMPS.get(path, ()):
                continue
            if statement in CIVIL_PICKER_DATES.get(path, ()):
                continue
            if path in DEADLINE_TESTS and TEST_DEADLINE.fullmatch(statement):
                continue
            yield f"{path}:{line} uses {match.group()!r} outside a timestamp or test deadline."


def check_sources():
    for bad in (
        "ROC_OBSERVE_DETAIL", "--host-observe-mode", "Bench.now()",
        "Date().timeIntervalSince(start)", "-start.timeIntervalSinceNow", "Date() - start",
        "(Date().timeIntervalSince1970) - startedAt",
        "let start = Date()\nlet end = Date()\nlet elapsed = end - start",
        "let start = Date().timeIntervalSince1970\n"
        "let end = Date().timeIntervalSince1970\nlet elapsed = end - start",
    ):
        assert list(source_problems("host/app/Boot.swift", bad)), bad
    assert not list(source_problems("host/app/Boot.swift", "ROC_HOST_OBSERVE"))
    assert not list(source_problems("host/tests/Case.swift",
                                   "let deadline = Date(timeIntervalSinceNow: 3)"))
    assert list(source_problems("host/tests/Case.swift",
                               "let start = Date().timeIntervalSince1970"))
    assert not list(source_problems("host/elements/Pickers.swift",
                                   "Date(timeIntervalSince1970: Double(day * secondsPerDay))"))
    assert list(source_problems("host/elements/Pickers.swift", "let start = Date().timeIntervalSince1970"))
    paths = subprocess.check_output([
        "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--",
        "host", "cli", "scripts",
    ])
    problems = []
    # A missing ancestor hides every changed path below it. Keep the
    # recorder's explicit allowlist in step with the public vocabulary.
    element = re.compile(r'"(ui-[a-z0-9-]+)"')
    ui = set(element.findall(Path("platform/Ui.roc").read_text()))
    recorded = set(element.findall(Path("host/window/SyncObservation.swift").read_text()))
    for name in sorted(ui - recorded):
        problems.append(f"SyncObservation drops paths containing {name}.")
    for name in sorted(recorded - ui):
        problems.append(f"SyncObservation admits {name} outside platform/Ui.roc.")
    for path in filter(None, os.fsdecode(paths).split("\0")):
        data = Path(path).read_bytes()
        if Path(path).suffix in (".json", ".md") or b"\0" in data:
            continue
        problems.extend(source_problems(path, data.decode()))
    if problems:
        raise SystemExit("\n".join(problems))
    print("PASS one recorder switch and one monotonic host clock")


def spread(times):
    # Match the harness's documented resolution and nearest sample indices.
    us = sorted((ns + 500) // 1000 for ns in times)
    result = []
    for pct in (50, 95, 100):
        pos = ((len(us) - 1) * pct + 50) // 100
        tenths = (us[pos] + 50) // 100
        result.append(f"{tenths // 10}.{tenths % 10}")
    return "/".join(result)


def verify_grid(db, output):
    flags = dict(db.execute("SELECT key,value FROM metadata"))
    assert flags["forced_display"] == flags["poison"] == "1", flags
    assert not list(db.execute("PRAGMA foreign_key_check"))
    ticks = db.execute("""
        SELECT min(t.kind),max(t.kind),k.turns,count(*),k.turn_ns,k.apply_ns,
               k.sync_ns,k.forced_display_ns,sum(t.engine_ns),sum(t.apply_ns)
        FROM ticks k JOIN turns t ON t.tick_id=k.id
        GROUP BY k.id ORDER BY k.start_ns
    """)
    groups = {"mount": [], "hover": [], "timer": []}
    kinds = {"mount": "mount", "event": "hover", "effect-answer": "timer"}
    for kind, last, turns, rows, engine, apply, layout, display, engines, applies in ticks:
        assert (kind, turns, engine, apply) == (last, rows, engines, applies)
        groups[kinds[kind]].append((turns, engine, apply, layout, display, engine+apply+layout+display))
    actual = [line for line in output.splitlines() if re.match(r"bench: \w+ n ", line)]
    expected = []
    for name, samples in groups.items():
        assert samples, f"Missing Grid {name} samples."
        line = f"bench: {name} n {len(samples)} turns {sum(s[0] for s in samples)}"
        for col, label in enumerate(("engine", "apply", "layout", "display", "total"), 1):
            line += f" | {label} {spread(s[col] for s in samples)}"
        expected.append(line)
    assert sorted(actual) == sorted(expected), (actual, expected)
    traces = re.findall(r"turn: engine (\d+) ms, host (\d+) ms, (\d+) bytes", output)
    turns = db.execute("""
        SELECT engine_ns / 1000000, (end_ns - start_ns - engine_ns) / 1000000, command_bytes
        FROM turns ORDER BY end_ns
    """)
    assert [tuple(map(int, trace)) for trace in traces] == list(turns)
    print("PASS Grid stats and trace agree with the recorded ticks and turns")


def run_bench(program, setup, steps, capture, **settings):
    """Drive the built bench app through one spec that is not kept as a file."""
    wire = subprocess.check_output([
        "roc-stable", "scripts/lower_spec.roc", "--",
        f'(test "timing" (setup {setup}) (steps {steps}))',
    ], text=True)
    env = {key: value for key, value in os.environ.items()
           if key not in ("ROC_STORAGE_SUITE", "ROC_BENCH", "ROC_TRACE", "ROC_POISON")}
    env.update(settings, ROC_HOST_OBSERVE=f"lossless,to={capture}")
    return subprocess.run([program, "--spec", "bench/app"], env=env, input=wire, text=True,
                          timeout=60, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)


def grid(program):
    with tempfile.TemporaryDirectory(dir=Path("build").resolve()) as tmp:
        capture = Path(tmp) / "grid.db"
        run = run_bench(program, '(live-effects) (local-storage "bench-scenario" "grid") (local-storage "bench-size" "400")',
                        '(wait 100) (sweep 40 60 200 150 12 5) (wait 700) (stats)', capture,
                        ROC_BENCH="1", ROC_TRACE="1", ROC_POISON="1")
        try:
            run.check_returncode()
            with sqlite3.connect(capture.as_uri() + "?mode=ro", uri=True) as db:
                verify_grid(db, run.stdout)
        except Exception:
            print(run.stdout, file=sys.stderr)
            raise


def verify_rows(db, output, forced, count):
    flags = dict(db.execute("SELECT key,value FROM metadata"))
    assert flags.get("forced_display") == ("1" if forced else None), flags
    assert not list(db.execute("PRAGMA foreign_key_check"))
    scrolls = list(db.execute("""
        SELECT sync_ns,forced_display_ns FROM ticks WHERE kind='scroll' AND turns=0
    """))
    assert len(scrolls) == count and all(layout > 0 for layout, _ in scrolls), scrolls
    shown = list(db.execute("""
        SELECT layout_ns,forced_display_ns FROM ticks WHERE kind='show' AND turns=0
    """))
    if not forced:
        assert not shown, shown
        assert db.execute("SELECT max(forced_display_ns) FROM ticks").fetchone() == (0,)
        return

    layouts, displays = zip(*scrolls)
    assert all(display > 0 for display in displays), scrolls
    expected = (f"bench: scroll/scroll n {count} turns {count}"
                " | engine 0.0/0.0/0.0 | apply 0.0/0.0/0.0"
                f" | layout {spread(layouts)} | display {spread(displays)}"
                f" | total {spread(layout + display for layout, display in scrolls)}")
    assert expected in output.splitlines(), expected

    [(layout, display)] = shown
    assert layout > 0 and display > 0, shown

    def ms(ns):
        tenths = (ns + 50_000) // 100_000
        return f"{tenths // 10}.{tenths % 10}"

    first_display = [line for line in output.splitlines() if line.startswith("bench: first-display ")]
    assert len(first_display) == 1, first_display
    assert first_display[0].endswith(f"| shown layout {ms(layout)} display {ms(display)}"), first_display


def rows(program):
    with tempfile.TemporaryDirectory(dir=Path("build").resolve()) as tmp:
        for forced in (True, False):
            scrolls = "(scroll 30) (scroll 70) (scroll 160) (scroll 0)"
            steps = f'(phase "scroll") {scrolls} (stats)' if forced else scrolls
            capture = Path(tmp) / f"rows-{forced}.db"
            run = run_bench(program, '(live-effects) (local-storage "bench-scenario" "list") (local-storage "bench-size" "200")',
                            steps, capture, **({"ROC_BENCH": "1"} if forced else {}))
            try:
                run.check_returncode()
                with sqlite3.connect(capture.as_uri() + "?mode=ro", uri=True) as db:
                    verify_rows(db, run.stdout, forced, count=4)
            except Exception:
                print(run.stdout, file=sys.stderr)
                raise
    print("PASS Rows scroll and first-display stats agree with recorded ticks")
    print("PASS a Rows capture with ROC_BENCH unset records scrolls without forcing display")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--bench"]:
        program = sys.argv[2]
        grid(program)
        rows(program)
    else:
        check_sources()
