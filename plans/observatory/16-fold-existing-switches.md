---
title: Give ROC_TRACE, ROC_BENCH and the observatory one set of timing points
area: observatory
kind: refactor
size: M
depends_on: ["Record layout passes, effects and worker jobs in a capture", "Record Roc allocations per turn and worker job in a capture", "Record surface frames and audio/visual timing in a capture", "Print a capture's summary when the app exits", "Unit-test the Swift host in the check gate", "Read the host's ROC_* variables once, into one Settings value", "Report turns, layout and effects to observers through one probe"]
needs_roc_signals_release: no
touches: [host/app/Host.swift, host/app/App.swift, host/app/Main.swift, host/core/Settings.swift, host/core/Probe.swift, host/core/HostClock.swift, host/driver/Bench.swift, host/audio/AVTiming.swift, host/drawing/SurfaceMetal.swift, host/drawing/SurfaceShaders.swift, host/workers/Workers.swift, host/abi/Runtime.swift, host/window/Hover.swift, host/driver/Spec.swift, host/driver/Script.swift, host/audio/Audio.swift, host/effects/Http.swift, host/observe/Observe.swift, scripts/check_all.roc, docs/architecture.adoc, docs/tool.adoc, docs/specs.adoc]
---

An author has one answer to "how do I see what my app is doing": record it.
The older switches stay for what a capture cannot do, live text while the
app runs, and stop measuring the same things a second way. Today a turn is
timed twice when `ROC_BENCH` and `ROC_TRACE` are both set
(`host/app/Host.swift`), the host's clock was `Bench.now()` (`Double`
seconds) at 37 sites in 11 files, a worker job's duration
came from the wall clock (`host/workers/Workers.swift`), and `trace` read the
environment on every call (`host/app/Host.swift`).

## Host work

Each switch, and what happens to it:

| Switch | Today | After |
|---|---|---|
| `ROC_TRACE=1` | lines on standard error from about 28 call sites in 7 files | stays, as live text via the `Probe` observer (`Settings.tracing`). Its lines are never copied into a capture, because they hold URLs (`host/effects/Http.swift`), which a capture must not. |
| `ROC_BENCH=1` | its own samples per operation, a panel in the window, and the `(stats)` and `(phase)` spec steps (`host/driver/Bench.swift`) | the panel and the two steps stay and read the recorder's / `Probe`'s timing points (`Settings.bench`). `Bench` keeps no clock and no timing code of its own. |
| `ROC_SURFACE_TIMING=1` | mean and worst GPU time every 2 seconds (`host/drawing/SurfaceMetal.swift`) | stays, as live text while tuning a shader, printed from the frame record the capture also gets. |
| `ROC_AV_TIMING=1` | a ring of 4,096 frames, a line every 5 seconds, and the gate of the sync specs (`host/audio/AVTiming.swift`) | stays. The ring is filled from the same frame record. |
| `ROC_POISON=1` | fills each block with 0x5A (`host/abi/Runtime.swift`) | unchanged (`Settings.poisonAllocations`), and named in a capture's `metadata`. |
| spec allocation counts | `countAllocations`, on only under `ROC_SPEC` (`host/abi/Runtime.swift`) | already one tally with the capture (`07-allocation-totals.md`). |

Two host-refactor issues do part of this, and this issue depends on both.
"Read the host's ROC_* variables once, into one Settings value" (`host/core/Settings.swift`,
locked in Developer ID bundles by `security/03`) removes the per-call reads
and `Host.tracing` (`host/workers/Workers.swift`). "Report turns, layout and
effects to observers through one probe" (`host/core/Probe.swift`) gives the
host one monotonic nanosecond clock (`HostClock.now()` in
`host/core/HostClock.swift`, backed by `clock_gettime_nsec_np(CLOCK_UPTIME_RAW)`),
and makes `Bench` an observer. What is left for this issue:

- One measurement. The bench panel, the `(stats)` and `(phase)` steps, the
  trace's turn line and the frame reports read the durations the recorder /
  `Probe` takes, and keep no timing of their own. `Bench`'s forced
  `displayIfNeeded` (`host/driver/Bench.swift`) stays behind `ROC_BENCH`, since
  forcing a draw changes what is measured, and a capture's `metadata`
  records `forced_display = '1'` when it was on.
- No wall clock for durations. Durations that used `Date()` (`performed`,
  `endBy`, `workerReplied` in `host/workers/Workers.swift`) use `HostClock.now()`.
- One switch for the recorder. Detail, sampling, the buffer's size, the
  waiting mode, budget sentry, and signposts are settings of `ROC_HOST_OBSERVE`,
  as `02`–`15` define them. A gate check in `scripts/check_all.roc` verifies
  that no second recorder variable or flag (`ROC_OBSERVE_*`, `--host-observe-*`),
  no `Bench.now()` clock calls, and no `Date()` duration diffs exist in
  `host/`, `cli/`, or `scripts/`.

Everything here runs where it runs today: the timing scope on the main
thread (`@MainActor`), a job's times on its worker thread/coroutine (using
`HostClock.now()` outside Roc calls).

The `bench:` lines a `(stats)` step prints keep their text and their place
on standard output, so the harnesses' `run.sh` scripts read them unchanged
(`bench/grid/run.sh`).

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

## Decisions

- **Keep `ROC_TRACE=1` as live stderr output**: Keep `ROC_TRACE` for live diagnostics containing URLs and file paths that captures intentionally omit for privacy, without duplicating timing logic.
- **Keep the `ROC_BENCH=1` HUD**: Keep the live bench HUD for interactive stress tests (`LIVE=1`) where live pointer latency must be seen during movement rather than post-run.

## Acceptance Criteria

- [ ] `Bench` (`host/driver/Bench.swift`), `ROC_TRACE`, `SurfaceMetal`, and `AVTiming` consume timing and frame data from `Probe` (`host/core/Probe.swift`), `HostClock.now()` (`host/core/HostClock.swift`), and the shared recorder points with zero duplicate clocks or `Bench.now()` calls.
- [ ] All worker job duration measurements in `host/workers/Workers.swift` use `HostClock.now()` instead of `Date()`; `metadata` records `forced_display = '1'` when `ROC_BENCH` forces `displayIfNeeded`.
- [ ] `scripts/check_all.roc` verifies zero occurrences of `ROC_OBSERVE_*`, `--host-observe-*`, `Bench.now`, or `Date()` duration diffs across `host/`, `cli/`, and `scripts/`.
- [ ] `bench` stage (`bench/grid` and `bench/rows` `--smoke`) passes and asserts that `(stats)` percentiles agree with percentiles queried from a recorded `bench/grid` capture's `ticks`.
- [ ] `docs/tool.adoc`, `docs/specs.adoc`, and `docs/architecture.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- This repository: `host/driver/Bench.swift`, `host/audio/AVTiming.swift`,
  `docs/tool.adoc` ("Environment variables"), `docs/specs.adoc` ("The spec protocol"),
  `bench/grid/README.adoc`, `bench/rows/README.adoc`.
- Windows precedent: `host/src/work.rs` (`Span`, one set of spans read by
  the recorder, the sentry and `expect-work`); `host/src/observe/config.rs`
  (settings read once).
