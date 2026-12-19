---
title: Print a capture's summary when the app exits
area: observatory
kind: feature
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate"]
needs_roc_signals_release: no
touches: [host/observe/ObserveSummary.swift (new), host/observe/Observe.swift, host/observe/ObserveWriter.swift, models/observe_writer.qnt, host/tests/ObserveWriterModelTests.swift, host/tests/ObserveSummaryTests.swift (new), scripts/check_all.roc, docs/observatory.adoc, docs/captures.adoc]
---

An author who records a session reads what mattered in it the moment the app
quits: where the file is, whether the capture is complete, percentiles of
tick and turn time, and the slowest turn with its handler. Without this, a
recorded run ends with a path, and nothing is learned until the author opens
the file with a query. The closest thing today is the `bench:` lines a
spec's `(stats)` step prints under `ROC_BENCH=1` (`host/driver/Bench.swift`),
which need a spec and name no handler.

## Host work

After the writer finalizes the capture (`COMMIT` of `metadata.final_state`),
it reads the figures back from the
file with SQL and prints them to standard error. Reading them back, as the
Windows host does, means the summary and the query pack can never disagree.
Standard output stays the spec protocol's (`host/driver/Spec.swift`), and the
spec runner shows the end of standard error only when a spec fails
(`cli/SpecRun.roc`).

```
roc-native-macos: observatory capture saved
  file          ~/Library/Application Support/org.example.todos/observatory/20261219T110104Z-8340.db
  recorded      29.1 s, standard detail, 26,018 rows, 1.0 MiB
  status        complete

             count        p50        p95        max
  tick       2,991    0.04 ms    0.69 ms  231.96 ms
  turn          71   24.71 ms   44.11 ms   67.05 ms

  slowest turn  67.05 ms  event, node 41 handler 7
  See docs/observatory.adoc to query it.
```

A capture recorded with `lossless` adds a line after `status`, from two
counters the writer keeps in `recorder_health`:

```
  pressure      wait: producers waited 412 times, 1.8 s in all
```

It tells the reader that the percentiles below include that time. A line
with nothing to report is left out. Later issues add their own lines
as their tables arrive: `sync`, `paint`, `slowest sync`, `effects`,
`workers`, `sentry`, `frames`, `memory`. When records were lost, `status`
says how many and from which family; a `summary lost` line follows when
ticks or turns were among them, because the table's counts are then low.

The whole report runs on the `roc-observe` thread. The main thread waits for
it in `applicationWillTerminate`. If the writer is still behind after 2
seconds, the host prints `observatory still writing about N MiB of records`
and waits up to a minute, so the capture can say what it lost. After a crash
(`fatal`) it waits at most 2 seconds and prints only the capture path. If
`recorder_failed` was set (for example, disk full) or the 60-second quit wait
expired (`giveUp`), the summary prints the incomplete status and path without
blocking further.

Percentiles are nearest rank, computed in SQL with `ROW_NUMBER`, so the host
sorts nothing. When `ticks` or `turns` is empty (such as an immediate crash
or `output_limit` before mount), `sqlite3_column_type` detects `SQLITE_NULL`
so empty rows are omitted rather than printed as `0.00 ms`. Tie-breaking for
`slowest turn` uses `ORDER BY (end_ns - start_ns) DESC, id ASC LIMIT 1` for
deterministic output. Times are formatted from whole `Int64` microseconds
with `Host.decimal` (`ns / 1000`), because sorting or formatting a `Double`
through the standard library needs runtime symbols the catalog does not own
(`host/driver/Bench.swift`, `host/audio/AVTiming.swift`).

## Modelling

Quint: this issue extends `models/observe_writer.qnt` with the end of a
session as the main thread sees it. It adds a `quitting` state for the main
thread and three actions: `stillWriting` (the 2 second wait expired and the
notice was printed), `giveUp` (the 60 second wait expired) and `summarize`.
The new invariants: `summarize` happens only in phase `Final` and at most
once; after `crash` the summary is never printed and the path always is;
`giveUp` leaves `finalState` other than `complete`; and the main thread
always leaves `quitting`, whatever the writer does. The witness
`slowWriterAtQuitTest` walks a quit with a backlog through `stillWriting`
to a complete capture. `host/tests/ObserveWriterModelTests.swift` gains the
three actions, with the waits shortened by a clock the test supplies.

roc-star: none. The summary is formatted in Swift and this issue adds no
Roc.

## Tests

The `examples` stage check from "Record ticks and turns to a SQLite capture
with ROC_HOST_OBSERVE" also asserts that standard error ends with a summary
whose `status` is `complete` and whose `turn` count equals the number of
rows in `turns`. `host/tests/ObserveSummaryTests.swift` formats fixed captures
and compares the exact output for: a complete capture, a `lossless` capture
with wait counts, a capture with `gaps` (`summary lost` line), an empty
capture (`0` turns/ticks, `SQLITE_NULL` handling), and a `recorder_failed`
capture.

## Documentation

- `docs/observatory.adoc` gains "Read the summary" (how-to), which follows
  "Record a session" and reads the summary that session in Contacts
  (`examples/contacts`) prints: which line to read first, and what to do
  when a `summary lost` or a `pressure` line appears.
- `docs/captures.adoc` gains "The exit summary" (reference): each line,
  the table its figure comes from, and the two waits at exit.
- Release notes: "A recorded run prints a summary of its capture when the
  app quits."

## Examples

Contacts (`examples/contacts`) is the subject of the how-to. No app's code
changes, so there is no new code for a reader, and nothing is added to a
README.

## Acceptance Criteria

- [ ] `host/observe/ObserveSummary.swift` queries the finalized capture on `roc-observe` using `ROW_NUMBER()` nearest-rank percentiles, checks `sqlite3_column_type` for `SQLITE_NULL` on empty tables, formats durations from `Int64` microseconds without `Double` stdlib metadata, and breaks `slowest turn` ties deterministically.
- [ ] `applicationWillTerminate` waits 2 s before printing `observatory still writing about N MiB of records` and up to 60 s total; `fatal` waits at most 2 s and prints only the capture path.
- [ ] `models/observe_writer.qnt` includes `quitting`, `stillWriting`, `giveUp`, and `summarize`, satisfies all `allInvariants` and `slowWriterAtQuitTest`, and passes `host/tests/ObserveWriterModelTests.swift` with an injected test clock.
- [ ] `host/tests/ObserveSummaryTests.swift` passes under `blueprint run check -- host-tests` for complete, `lossless`, gapped (`summary lost`), empty, and `recorder_failed` captures.
- [ ] `examples` stage verifies Counter's `increment` stderr ends with the summary whose `status` is `complete` and `turn` count equals `SELECT COUNT(*) FROM turns`.
- [ ] `docs/observatory.adoc` and `docs/captures.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- Windows precedent: `host/src/observe/summary.rs`; `docs/observatory.adoc`
  ("Turn on recording", the summary and its `summary lost`, `detail lost`
  and `advice` lines); `host/src/observe/mod.rs` (`stop`, the 2 second and
  60 second waits).
- https://www.sqlite.org/windowfunctions.html
