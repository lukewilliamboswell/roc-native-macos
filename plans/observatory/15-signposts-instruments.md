---
title: Emit signpost intervals so Instruments shows turns and frames
area: observatory
kind: feature
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Add --observe to macos.roc dev, run and test"]
needs_roc_signals_release: no
touches: [cli/Observing.roc, host/Signposts.swift (new), host/Observe.swift, host/Host.swift, host/Views.swift, host/Workers.swift, host/Drawing.swift, host/interfaces.json, host/PROVENANCE.md, docs/observatory.adoc, docs/architecture.adoc, docs/tool.adoc]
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
second switch. `signposts,to=none` emits the intervals and writes no
file. `to=none` is defined in "Judge each layout pass with a budget
sentry", and this issue adds it as defined there if that one has not
landed. In the tool, `Observing.Settings` gains
`signposts : [NoSignposts, Signposts]`. Off, a record point pays the one-byte test it already
pays.

| Interval | Begins and ends | Thread |
|---|---|---|
| `turn` | around the engine call in `Host.timed` (`host/Host.swift:216`) | main |
| `sync` | around `Host.sync` (`host/Views.swift:883`) | main |
| `job` | around a worker's guarded call (`host/Workers.swift:516`) | that worker |
| `frame` | around a surface's `tick` (`host/Drawing.swift:640`) | main |

All four use one subsystem, `roc-native-macos`, and the category
`observatory`, so Instruments' os_signpost instrument shows them as one
group. An interval's metadata is numbers the capture also holds: the turn's
kind, node and handler, the sync's changed nodes, the job's id. A turn's
signpost carries the capture's turn id, so a row in the capture names an
interval in the trace. No text an app or a user wrote is
emitted, so the privacy rule of a capture holds for a trace.

The API is `OSSignposter` from the `os` module: `beginInterval`,
`endInterval` and `emitEvent`, available since macOS 12, below the host's
floor of macOS 15. Its symbols are new to the catalog and come from a
library that is new to it, the Swift overlay of the `os` module, plus
whatever `libSystem` symbols the overlay's inlined code references. The
build's audit names them.

## Modelling

Quint: none. A signpost interval begins and ends inside one scope on one
thread, at the record points the recorder already has. It adds no state
that outlives the scope and nothing that interleaves.

roc-star: none. This issue adds no Roc.

## Tests

A driven spec cannot see a signpost, because only a tool that is listening
receives one. The gate checks what it can: the counter's spec runs with
`ROC_HOST_OBSERVE=signposts,to=…` and passes, and the
`matrix` stage links every build with the new symbols. A host unit test
checks that each interval that begins also ends when the scope exits by an
error path. A contributor verifies the timeline by hand in Instruments, and
`docs/contributing.adoc` says how.

## Documentation

- `docs/observatory.adoc` gains "Profile with Instruments" (how-to),
  written against Music (`examples/starter`): start it with
  `--observe=signposts`, attach Instruments, play a song, and read the
  `frame` intervals against the GPU track. It covers finding a capture's
  turn in a trace by its id and when to reach for which tool, and says
  that Instruments needs Xcode and a capture does not.
- `docs/tool.adoc`, "Environment variables" (reference): the settings
  table of `ROC_HOST_OBSERVE` gains `signposts`, and
  `signposts,to=none` for intervals with no capture file.
- `docs/architecture.adoc`, "The recorder" (explanation), says the
  signposts share its record points.
- Release notes: "`--observe=signposts` shows turns, layout passes,
  worker jobs and frames in Instruments."

## Examples

Music (`examples/starter`) is the subject of the how-to, since it has
turns, worker jobs and frames at once. No app's code changes, and nothing
is added to a README.

## Open questions

- Is there admissible evidence for the signpost symbols? `host/PROVENANCE.md`
  accepts a Swift symbol whose declaration is in an open-source module, and
  the `os` overlay's source is not published. The C interface is macros
  over a function Apple does not document, and `kdebug_signpost` is
  deprecated since macOS 10.15. Recommendation: decide this before any
  code. If Apple's documentation pages for `OSSignposter` are accepted as
  evidence for the mangled names the audit reports, proceed. If they are
  not, close this issue, and rely on Instruments' Time Profiler with the
  capture's timestamps for alignment.
- On by a setting, or always on while recording? Recommendation: the
  setting. It keeps an ordinary recorded run from calling into the overlay
  on every turn, and costs an author one word.

## References

- https://developer.apple.com/documentation/os/ossignposter
- https://developer.apple.com/documentation/os/ossignposter/begininterval(_:id:)
- https://developer.apple.com/documentation/os/recording-performance-data
- https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/kdebug_signpost.h
  (the deprecation)
- This repository: `host/PROVENANCE.md`, `docs/architecture.adoc` ("Linker
  inputs: no Apple SDK files").
- Windows precedent: none found. The Windows host records to its capture
  and has no second sink.
