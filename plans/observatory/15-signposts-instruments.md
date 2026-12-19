---
title: Emit signpost intervals so Instruments shows turns and frames
area: observatory
kind: feature
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Add --observe to macos.roc dev, run and test"]
needs_roc_signals_release: no
touches: [cli/Observing.roc, tests/star/tool-args/correctness.roc, host/core/Settings.swift, host/observe/Signposts.swift (new), host/observe/Observe.swift, host/app/Host.swift, host/window/WindowHost.swift, host/window/Views.swift, host/workers/Workers.swift, host/drawing/Drawing.swift, host/tests/SignpostsTests.swift (new), host/interfaces.json, host/PROVENANCE.md, docs/observatory.adoc, docs/architecture.adoc, docs/architecture-build.adoc, docs/tool.adoc, docs/checking.adoc]
---

An author who profiles an app in Instruments sees the platform's own
intervals on the timeline: each Roc turn, each layout pass, each worker job
and each surface frame, lined up with Time Profiler's samples and the GPU
track. Today Instruments shows a Roc app as unnamed time on the main
thread, because the host emits no signposts: the catalog has no signpost
symbol (`host/interfaces.json`) and the host imports no `os` module. A
capture answers which handler was slow. Instruments answers which machine
code was running inside it, and the two meet on the turn.

## Host work

Signposts are a second sink for record points the recorder already has,
and they complement the capture. They replace none of it: a capture is
read with SQL by handler and node, needs no Xcode, and is checked in the
gate, and Instruments does none of those. Instruments in turn samples
stacks and reads GPU counters, which the host cannot.

The sink is a setting of the one variable: `ROC_HOST_OBSERVE=signposts`, or
`roc macos.roc dev --observe=signposts`. A run that asks for it records a
capture too, so the trace and the capture come as a pair, and there is no
second switch. This issue also introduces `to=none` so
`ROC_HOST_OBSERVE=signposts,to=none` emits the intervals without opening a
capture file, allocating buffers, or starting `roc-observe`. In
`cli/Observing.roc` (`host/core/Settings.swift` in Swift), `Destination` gains
`NoFile`, `Settings` gains `signposts : [NoSignposts, Signposts] ?? NoSignposts`,
and `ParseError` gains `NothingToRecord` (`to=none` with no non-file sink such
as `signposts`) and `NothingToKeep` (`lossless` or `max=N` combined with
`to=none`). `tests/star/tool-args/correctness.roc` updates its generator and
round-trip properties for both. Off, a record point pays the one-byte test it
already pays.

| Interval | Begins and ends | Thread |
|---|---|---|
| `turn` | around the engine call in `Host.timed` (`host/app/Host.swift`) | main |
| `sync` | around `WindowHost.sync` (`host/window/WindowHost.swift`, `host/window/Views.swift`) | main |
| `job` | around a worker's guarded call in `WorkerThread.run` (`host/workers/Workers.swift`), outside `_setjmp`/`_longjmp` | that worker |
| `frame` | around a surface's `tick` (`host/drawing/Drawing.swift`) | main |

All four use one subsystem, `roc-native-macos`, and the category
`observatory`, so Instruments' os_signpost instrument shows them as one
group. An interval's metadata is numbers the capture also holds: the turn's
kind, node and handler, the sync's changed nodes, the job's id. A turn's
signpost carries the capture's turn id, so a row in the capture names an
interval in the trace. Each scope pairs `beginInterval` with `endInterval` via
`defer` (and for worker jobs, runs strictly outside the guarded call's
`_setjmp`/`_longjmp` frame so an unwind never skips `endInterval` or leaves
Swift values live across `longjmp`). No text an app or a user wrote is
emitted, so the privacy rule of a capture holds for a trace.

The API is `OSSignposter` from the `os` module: `beginInterval`,
`endInterval` and `emitEvent`, available since macOS 12, below the host's
floor of macOS 15. Its symbols join `host/interfaces.json` under the new
`libswiftos` entry (`/usr/lib/swift/libswiftos.dylib`) with
`developer.apple.com/documentation/os/ossignposter` and Swift ABI mangling
(`swiftlang/swift`, `docs/ABI/Mangling.rst`) as evidence, alongside
`host/PROVENANCE.md` updated to admit Apple-documented Swift overlays. The
build's audit verifies that `Signposts.o` references zero undocumented
private C `_os_*` symbols.

## Modelling

Quint: none. A signpost interval begins and ends inside one scope on one
thread, at the record points the recorder already has. It adds no state
that outlives the scope and nothing that interleaves.

roc-star: none. This issue adds no Roc.

## Tests

A driven spec cannot see a signpost, because only a tool that is listening
receives one. The gate checks what it can: the counter's spec runs with
`ROC_HOST_OBSERVE=signposts,to=…` and once with `signposts,to=none` (confirming
no capture file is written) and passes, and the `matrix` stage links every
build with the new symbols. `host/tests/SignpostsTests.swift` verifies that
every `beginInterval` pairs with `endInterval` on both normal return and
error/unwind paths, and `expect`s in `cli/Observing.roc` check `signposts`
and `to=none` parsing. A contributor verifies the timeline by hand in
Instruments, and `docs/checking.adoc` says how.

## Documentation

- `docs/observatory.adoc` gains "Profile with Instruments" (how-to),
  written against Music (`examples/starter`): start it with
  `--observe=signposts`, attach Instruments, play a song, and read the
  `frame` intervals against the GPU track. It covers finding a capture's
  turn in a trace by its id and when to reach for which tool, and says
  that Instruments needs Xcode and a capture does not.
- `docs/tool.adoc`, "Environment variables" (reference): the settings
  table of `ROC_HOST_OBSERVE` gains `signposts` and `to=none` (`signposts,to=none`
  for intervals with no capture file).
- `docs/architecture.adoc`, "The recorder" (explanation), says the
  signposts share its record points.
- `docs/architecture-build.adoc`, "Linker inputs: no Apple SDK files" and
  `host/PROVENANCE.md` list `libswiftos` and its `developer.apple.com` + Swift
  ABI mangling evidence.
- `docs/checking.adoc` gains the manual Instruments timeline check step.
- Release notes: "`--observe=signposts` shows turns, layout passes,
  worker jobs and frames in Instruments."

## Examples

Music (`examples/starter`) is the subject of the how-to, since it has
turns, worker jobs and frames at once. No app's code changes, and nothing
is added to a README.

## Decisions

- **Admissible evidence for `OSSignposter`**: `host/PROVENANCE.md` admits `developer.apple.com` documentation + open-source Swift ABI mangling for `libswiftos` (`/usr/lib/swift/libswiftos.dylib`) `OSSignposter` symbols, matching how Apple frameworks are cataloged. Undocumented private C `_os_signpost_*` symbols are never added to `host/interfaces.json` without public documentation or open-source declarations.
- **Explicit `signposts` setting**: Keep signposts gated behind `signposts` in `ROC_HOST_OBSERVE` / `--observe=signposts` rather than enabling them on every recorded run, avoiding `os` overlay calls during normal captures and benchmarks.

## Acceptance Criteria

- [ ] `cli/Observing.roc`, `tests/star/tool-args/correctness.roc`, and `host/core/Settings.swift` support `signposts` and `to=none` (`NothingToRecord` when `to=none` has no non-file sink, `NothingToKeep` when `to=none` pairs with `lossless` or `max=N`).
- [ ] `host/observe/Signposts.swift` emits `turn`, `sync`, `job`, and `frame` intervals under subsystem `roc-native-macos` / category `observatory` with numeric metadata only, pairing every `beginInterval` with `endInterval` (and running `job` signposts outside `_setjmp`/`_longjmp`).
- [ ] `host/interfaces.json` and `host/PROVENANCE.md` catalog `libswiftos` with admissible `developer.apple.com` + Swift ABI mangling evidence and zero undocumented private C `_os_*` symbols; `blueprint run build -- host --reproduce` passes for both targets.
- [ ] `host/tests/SignpostsTests.swift` passes under `blueprint run check -- host-tests`, `matrix` links all builds, and `examples` verifies Counter's spec passes with both `signposts,to=...` and `signposts,to=none` (leaving no file).
- [ ] `docs/observatory.adoc`, `docs/tool.adoc`, `docs/architecture.adoc`, `docs/architecture-build.adoc`, and `docs/checking.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- https://developer.apple.com/documentation/os/ossignposter
- https://developer.apple.com/documentation/os/ossignposter/begininterval(_:id:)
- https://developer.apple.com/documentation/os/recording-performance-data
- https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/kdebug_signpost.h
  (the deprecation)
- This repository: `host/PROVENANCE.md`, `docs/architecture-build.adoc` ("Linker
  inputs: no Apple SDK files").
- Windows precedent: none. The Windows host records to its capture
  and has no second sink.
