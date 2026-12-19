---
title: Give ROC_TRACE, ROC_BENCH and the observatory one set of timing points
area: observatory
kind: refactor
size: M
depends_on: ["Record layout passes, effects and worker jobs in a capture", "Record Roc allocations per turn and worker job in a capture", "Record surface frames and audio/visual timing in a capture", "Print a capture's summary when the app exits", "Unit-test the Swift host in the check gate", "Read the host's ROC_* variables once, into one Settings value", "Report turns, layout and effects to observers through one probe"]
needs_roc_signals_release: no
touches: [host/Host.swift, host/Bench.swift, host/AVTiming.swift, host/SurfaceMetal.swift, host/SurfaceShaders.swift, host/Workers.swift, host/Runtime.swift, host/Hover.swift, host/Spec.swift, host/Script.swift, host/Audio.swift, host/App.swift, host/Observe.swift, scripts/check_all.roc, docs/architecture.adoc, docs/tool.adoc, docs/specs.adoc]
---

An author has one answer to "how do I see what my app is doing": record it.
The older switches stay for what a capture cannot do, live text while the
app runs, and stop measuring the same things a second way. Today a turn is
timed twice when `ROC_BENCH` and `ROC_TRACE` are both set
(`host/Host.swift:216-224`), the host's clock is a `Double` of seconds read
through `Bench.now()` at 37 sites in 11 files, a worker job's duration
comes from the wall clock (`host/Workers.swift:1014`), and `trace` reads the
environment on every call (`host/Host.swift:448-450`).

## Host work

Each switch, and what happens to it:

| Switch | Today | After |
|---|---|---|
| `ROC_TRACE=1` | lines on standard error from about 28 call sites in 7 files | stays, as live text. Its lines are never copied into a capture, because they hold URLs (`host/Http.swift:133`), which a capture must not. |
| `ROC_BENCH=1` | its own samples per operation, a panel in the window, and the `(stats)` and `(phase)` spec steps (`host/Bench.swift`) | the panel and the two steps stay and read the recorder's timing points. `Bench` keeps no clock and no timing code of its own. |
| `ROC_SURFACE_TIMING=1` | mean and worst GPU time every 2 seconds (`host/SurfaceMetal.swift:692-706`) | stays, as live text while tuning a shader, printed from the frame record the capture also gets. |
| `ROC_AV_TIMING=1` | a ring of 4,096 frames, a line every 5 seconds, and the gate of the sync specs (`host/AVTiming.swift:28-35`) | stays. The ring is filled from the same frame record. |
| `ROC_POISON=1` | fills each block with 0x5A (`host/Runtime.swift:54`) | unchanged, and named in a capture's `metadata`. |
| spec allocation counts | `countAllocations`, on only under `ROC_SPEC` (`host/Runtime.swift:50`) | already one tally with the capture, from "Record Roc allocations per turn and worker job in a capture". |

Two host-refactor issues do part of this, and this issue depends on both.
"Read the host's ROC_* variables once, into one Settings value" removes the
per-call read and `Host.tracing` (`host/Workers.swift:863`). "Report turns,
layout and effects to observers through one probe" gives the host one clock
in nanoseconds in place of `Bench.now()`, and makes `Bench` an observer.
What is left for this issue:

- One measurement. The bench panel, the `(stats)` and `(phase)` steps, the
  trace's turn line and the frame reports read the durations the recorder
  takes, and keep no timing of their own. The bench's forced
  `displayIfNeeded` (`host/Bench.swift:90`) stays behind `ROC_BENCH`, since
  forcing a draw changes what is measured, and a capture's `metadata`
  records that it was on.
- No wall clock. Durations that used `Date()` (`host/Workers.swift:794`,
  `:1014`) use the host's clock.
- One switch for the recorder. Detail, sampling, the buffer's size, the
  waiting mode and the signpost sink are settings of `ROC_HOST_OBSERVE`, as
  "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE" defines
  them. This issue checks that no other variable or flag of the recorder's
  exists, in the host, the tool or the scripts, and that the gate, the
  bench harnesses and the host's unit tests all ask in those words.
  The budget sentry is among them: it is the `sentry` setting, and
  `sentry,to=none` is a sentry with no capture.

Everything here runs where it runs today: the timing scope on the main
thread, a job's times on its worker thread.

The `bench:` lines a `(stats)` step prints keep their text and their place
on standard output, so the harnesses' `run.sh` scripts read them unchanged
(`bench/grid/run.sh:77`, `:110`).

## Modelling

Quint: none. This issue moves timing code and removes a clock. It adds no
state and changes no transition.

roc-star: none. This issue changes no Roc. It is what makes the two tools
agree: once `(stats)` reads the recorder's timing points, a spec's
percentiles, a capture's turn rows and a `Bench.workload`'s growth all
describe the same engine call, measured once.

## Tests

The gate already covers the behaviour that must not change: `bench/grid`
and `bench/rows` run their `--smoke` with `ROC_BENCH=1` in the `bench`
stage, and the visualizer's `av-sync` and `av-pacing` specs gate on
`ROC_AV_TIMING`. A new check records `bench/grid`'s smoke run and asserts
that the percentiles `(stats)` prints equal the same percentiles computed
from the capture's ticks, which holds only when both read one measurement.
A check in the gate greps the host, the tool and the scripts for a second
recorder variable or flag and fails when it finds one.

## Documentation

- `docs/tool.adoc`, "Environment variables" (reference), says for each
  older switch what it is for now, and that everything else is a setting
  of `ROC_HOST_OBSERVE`.
- `docs/specs.adoc`, "The spec protocol" (reference), says the `metrics`
  observation reads the recorder's measurements.
- `docs/architecture.adoc`, "Effects and threads" (explanation),
  describes the one clock.
- Release notes: "`ROC_TRACE`, `ROC_BENCH`, `ROC_SURFACE_TIMING` and
  `ROC_AV_TIMING` keep working and share the recorder's measurements."

## Examples

None. No author-visible feature is added, no app's code changes, and the
bench harnesses are harnesses.

## Open questions

- Remove `ROC_TRACE` once a capture holds everything it prints?
  Recommendation: keep it. Its lines carry URLs and file job details that
  a capture leaves out on purpose, and it works with no file to open.
- Remove the bench panel? Recommendation: keep it for the harnesses. It
  shows latency while the pointer moves, which a capture shows only
  afterwards.

## References

- This repository: `host/Bench.swift`, `host/AVTiming.swift`,
  `docs/apps.adoc` today ("Under the hood", "Environment variables"),
  `bench/grid/README.adoc`, `bench/rows/README.adoc`.
- Windows precedent: `host/src/work.rs` (`Span`, one set of spans read by
  the recorder, the sentry and `expect-work`); `host/src/observe/config.rs`
  (settings read once).
