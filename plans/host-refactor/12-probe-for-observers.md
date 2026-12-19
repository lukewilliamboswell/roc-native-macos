---
title: Report turns, layout and effects to observers through one probe
area: host-refactor
kind: refactor
size: M
depends_on: ["Read the host's ROC_* variables once, into one Settings value", "Split Host into the app's engine side and a WindowHost per window", "Dispatch effects through one table and send every answer from one function"]
needs_roc_signals_release: no
touches: [host/interfaces.json, host/core/Probe.swift (new), host/core/HostClock.swift (new), host/app/Host.swift, host/app/App.swift, host/window/WindowHost.swift, host/window/Views.swift, host/window/Hover.swift, host/driver/Bench.swift, host/driver/Spec.swift, host/effects/Effects.swift, host/effects/Files.swift, host/effects/Http.swift, host/workers/Workers.swift, host/audio/Audio.swift, host/drawing/Drawing.swift, host/drawing/SurfaceMetal.swift, host/drawing/SurfaceShaders.swift, host/tests/ProbeTests.swift (new), docs/architecture.adoc, docs/tool.adoc]
---

Anything that watches the host (the bench timings, the trace, and the observatory's recorder) attaches at one set of points and keeps running across a reload. Today each observer is wired in by hand. `bench?.` is called at 14 places in 5 files (`host/app/Host.swift:136`, `157`, `168`, `179`, `220`, `222`, `435`; `host/window/Hover.swift:46`, `87`; `host/effects/Effects.swift:28`; `host/app/App.swift:55`). `trace(` is called in 7 files and builds `ROC_TRACE` checks cleanly through `Settings` (`host/app/Host.swift:223`, `448-450`). `Bench` is a field of `Host` (`host/app/Host.swift:54`), and a reload makes a fresh `Host` (`host/app/App.swift:76-85`), so its samples end at every reload. Time is read as `Bench.now()` 37 times in 11 files, by code that has nothing to do with the bench.

## Host work

`Probe` is a `@MainActor` protocol in `host/core/Probe.swift` whose methods all have empty default bodies, so an observer implements the ones it wants:

```swift
@MainActor
protocol Probe: AnyObject {
    func turnBegan(_ kind: TurnKind, at: UInt64)
    func engineReturned(batchBytes: Int, at: UInt64)
    func batchApplied(commands: Int, nodesChanged: Int, at: UInt64)
    func layoutEnded(measured: Bool, at: UInt64)
    func turnEnded(at: UInt64)
    func requestStarted(id: UInt32, kind: UInt16, at: UInt64)
    func requestAnswered(id: UInt32, last: Bool, bytes: Int, at: UInt64)
    func pointerMoved(eventTime: Double, at: UInt64)
    func windowShown(at: UInt64)
    func note(_ line: () -> String)
}
```

The probes are one immutable process-wide array filled once in `Main.main` from `Settings` (storing `Bench` only when `Settings.current.bench`, `TraceProbe` only when `Settings.current.trace`, plus the observatory observer if active) and passed to each `Host` / `WindowHost`, so a reload's fresh `Host` reports to the same observers without resetting `Bench` samples. With no observer the array is empty and each report is a loop over nothing; `note(_ line: () -> String)` skips evaluating the closure unless a trace-logging probe is present, so zero-probe and bench-only runs allocate nothing for trace strings. `Host.trace` stays as the name its call sites use and forwards to `note`.

The points are the ones the host has, gathered so that each is reported from one function:

- A turn. `Host.timed` (`host/app/Host.swift:216-224`) reports `turnBegan`, `engineReturned`, `batchApplied` and `turnEnded`. The mount goes through it already. The two file turns that call `apply` directly (`host/effects/Files.swift:260`, `host/workers/Workers.swift:1070`) go through it too, so no turn is invisible. That adds a `turn:` line for them under `ROC_TRACE` and a sample under `ROC_BENCH`, and changes nothing else.
- A layout pass. `WindowHost.sync` / `sync` (`host/window/Views.swift:883-932`) reports whether it measured the window.
- A request. The service dispatch table reports `requestStarted` (with protocol 26's `UInt16` kind), and `answer` reports `requestAnswered`.
- The pointer and the window, where `bench?.moved` and `bench?.shown` are called now.

`batchApplied`'s counts come from the batch loop, which counts the commands it reads and the nodes it marks dirty. `Bench.end` reads the window's views to count them (`host/driver/Bench.swift:84-106`); `Bench` keeps a weak reference to the active `Host` (updated on reload) for that view count, and `Probe` hands observers nothing else. `Bench` stays as a `Probe` implementation here; folding its duplicate timing onto `Observe`'s timing points is done in "Give ROC_TRACE, ROC_BENCH and the observatory one set of timing points".

`HostClock.now()` in `host/core/HostClock.swift` answers monotonic nanoseconds as a `UInt64`, replacing all 37 uses of `Bench.now()`. Because "Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE" lands earlier in milestone 3 and adds `clock_gettime_nsec_np(CLOCK_UPTIME_RAW)` to `host/interfaces.json`, `HostClock.now()` calls `clock_gettime_nsec_np(CLOCK_UPTIME_RAW)` directly (clamping elapsed deltas `end >= start ? end - start : 0` so arithmetic never underflows).

A probe is `@MainActor` and its methods are synchronous, called inside the turn they report, so a probe cannot suspend a turn. An observer that writes from another thread, as the observatory's recorder does, copies what it is given into `Sendable` values and hands them to its own writer.

The probe reports the page's side. What a worker job does is reported from where it runs, on an executor of the Zig runtime, by "Record layout passes, effects and worker jobs in a capture" through the recorder's own entry points, which keep rule 13 of the standing rules: no lock is held across a call into Roc. The pool's view of a job (sent, answered, cancelled) is main-actor state and reaches the probe as a request does.

The probe carries durations and counts. A step of a state machine that has a model is recorded with `Observe.transition` and `Observe.snapshot` at the transition itself, and is no probe method.

`Bench.Sample` becomes a struct here. It is a class today only to keep the type metadata for `Swift.Double` out of the link (`host/driver/Bench.swift:33-35`); that is one `libswiftCore` symbol whose seven siblings the catalog already has, and it joins `host/interfaces.json` with this issue.

The spec driver is not a probe. It is a controller: it calls the entry points a user's events call and reads the tree (`host/driver/Spec.swift:82-172`). After `Settings` and the `holds` method of the dispatch table, shipping code no longer asks whether a spec is driving it.

## Modelling

Quint: no state machine and no model. A probe is told what happened and cannot change it; the array of probes is written once before the first turn.

roc-star: no Roc changes, so no suite.

## Tests

No spec or dump changes. `ROC_BENCH=1` output for `bench/rows` and `bench/grid` keeps its format, with the two file turns now counted. A unit case in `host/tests/ProbeTests.swift` attaches a recording probe to a `Host` made without a program, applies a recorded batch, and checks the order `turnBegan`, `engineReturned`, `batchApplied`, `layoutEnded`, `turnEnded`. A second makes two `Host`s in turn, as a reload does, and checks that one probe saw both mounts.

## Documentation

- `docs/architecture.adoc`, new section "Observing the host" under "Host structure" (explanation): the probe's points, that each is reported on the main actor inside the turn it describes, and that an observer never changes what the host does. "Standing rules": rule 12 loses its mark.
- `docs/tool.adoc`, "Environment variables" (reference): `ROC_TRACE` and `ROC_BENCH` now cover file turns.
- Release notes: "`ROC_TRACE` and `ROC_BENCH` report the turns that deliver files."

## Examples

No home among the nine apps and no fixture: no app's code changes.

## Acceptance Criteria

- [ ] `host/core/Probe.swift` and `host/core/HostClock.swift` compile in `host/core/` without AppKit; process-wide probes outlive `Host` across `reload()`; `note(_:)` closures are not evaluated when no trace probe is registered.
- [ ] All 37 `Bench.now()` sites use `HostClock.now()`, `Host.timed` wraps mount, event, and both file turns, `WindowHost.sync` reports `layoutEnded`, service dispatch reports `requestStarted`/`requestAnswered`, and `Bench.Sample` is a struct with `Swift.Double` metadata added to `host/interfaces.json`.
- [ ] `host/tests/ProbeTests.swift` asserts exact event order (`turnBegan`, `engineReturned`, `batchApplied`, `layoutEnded`, `turnEnded`), multi-mount persistence across `reload()`, and lazy `note` non-evaluation; passes in plain, ASan, and TSan builds.
- [ ] `bench/rows` and `bench/grid` keep their `ROC_BENCH=1` format and performance bounds; all specs and `blueprint run check` pass.
- [ ] `docs/architecture.adoc` and `docs/tool.adoc` are updated and `blueprint run docs` builds cleanly.

## References

- The observatory area's needs: one function every turn passes through, services that outlive a `Host`, `apply` and `sync` reporting what they did, and one clock.
- `roc-native-windows/host/src/observe/` (`buffer.rs`, `writer.rs`, `sampler.rs`) and `roc-native-windows/host/src/window/turn_executor.rs`, the one place a turn runs.
- `docs/tool.adoc`, "Environment variables" (previously `docs/apps.adoc:1042`).
