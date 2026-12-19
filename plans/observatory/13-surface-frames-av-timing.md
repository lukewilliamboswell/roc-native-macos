---
title: Record surface frames and audio/visual timing in a capture
area: observatory
kind: feature
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [models/frame_records.qnt (new), host/tests/FrameRecordsModelTests.swift (new), host/drawing/Drawing.swift, host/drawing/SurfaceMetal.swift, host/audio/AVTiming.swift, host/audio/AudioAnalysis.swift, host/observe/Observe.swift, host/observe/ObserveWriter.swift, host/observe/ObserveSchema.swift, host/observe/ObserveSummary.swift, observatory/queries/frames.sql (new), cli/Observe.roc, docs/observatory.adoc, docs/captures.adoc, docs/test.adoc, docs/architecture-media.adoc, docs/conventions.adoc]
---

An author of an app with a drawing surface can see every frame of a session
afterwards: when its display refresh fired, how long the main thread spent
drawing it, when Metal presented it, how long the GPU took and whether it
was skipped. Today these facts exist only as text on standard error.
`ROC_SURFACE_TIMING=1` prints the mean and worst GPU time every 2 seconds
(`host/drawing/SurfaceMetal.swift`), and `ROC_AV_TIMING=1` keeps the last
4,096 frames in a ring and prints a summary every 5 seconds
(`host/audio/AVTiming.swift`). Neither can be joined to the turn that was
running when a frame was late.

## Host work

A display-paced frame starts in `FrameLink.fire` on the main thread
(`host/drawing/Drawing.swift`), which calls each surface's `tick`. When a
capture records:

- Each `fire` is a tick of kind `paint`, and its duration fills `paint_ns`.
  This is the one place the host itself paints, so the Windows meaning of a
  `paint` tick holds. A turn that runs inside a frame (a `frame` event the
  app subscribed to) nests in it as any turn does.
- Each frame a surface draws writes one row to a new table,
  `surface_frames`, at `standard` detail (truncating `surface` labels at
  128 UTF-8 bytes if longer).

```sql
CREATE TABLE surface_frames (
    id INTEGER PRIMARY KEY,
    tick_id INTEGER NOT NULL REFERENCES ticks (id),
    surface TEXT NOT NULL,
    renderer TEXT NOT NULL CHECK (renderer IN ('metal', 'core-graphics')),
    refresh_ns INTEGER NOT NULL,
    target_ns INTEGER NOT NULL,
    drawn_for_ns INTEGER NOT NULL,
    draw_ns INTEGER NOT NULL,
    presented_ns INTEGER,
    gpu_ns INTEGER,
    skipped INTEGER NOT NULL CHECK (skipped IN (0, 1))
);

CREATE TABLE audio_clicks (
    id INTEGER PRIMARY KEY,
    heard_ns INTEGER NOT NULL,
    latency_ns INTEGER NOT NULL
);
```

| Column | Holds |
|---|---|
| `tick_id` | the `paint` tick it was drawn in |
| `surface` | the surface's label (up to 128 UTF-8 bytes) |
| `renderer` | `'metal'` or `'core-graphics'` |
| `refresh_ns`, `target_ns` | the display link's `timestamp` and `targetTimestamp` |
| `drawn_for_ns` | the time the scene was drawn for |
| `draw_ns` | main-thread time spent drawing or encoding it |
| `presented_ns` | when Metal presented it; `NULL` for Core Graphics or when `presentedTime <= 0` / never presented |
| `gpu_ns` | GPU time; `NULL` for Core Graphics or when `gpuEndTime <= gpuStartTime` |
| `skipped` | `0` for a drawn frame, `1` when the GPU was too far behind |

The row is written when the frame is complete. A Core Graphics frame is
complete when `tick` returns. A Metal frame's presented time and GPU time
arrive in handlers (`addPresentedHandler`, `addCompletedHandler`) that hop to
`@MainActor` (`host/drawing/SurfaceMetal.swift`), so its row is written on
the main thread from the later of the two, or as skipped when `frame` returns
false (`host/drawing/Drawing.swift`). A frame still waiting when its surface
retires or the capture stops is flushed then, with `NULL` for what never
arrived. No record is taken on a Metal callback thread or on the audio render
thread.

The times share the recorder's clock without conversion. The display link,
Core Audio's host times and `ProcessInfo.systemUptime` are one clock
(`docs/architecture-media.adoc`, "Frames"), and `CLOCK_UPTIME_RAW` is that clock
in nanoseconds.

For audio/visual sync the capture gains a second table, `audio_clicks`: one
row per click onset the analysis found, with the time it was heard (the
render stamp's host time plus the click's place in its buffer plus the
output latency, as `AVTiming` computes it today) and the output latency
used. The `AURenderCallback` (`host/audio/AudioAnalysis.swift`) never locks,
never allocates, and never calls `Observe`; it writes timestamps into its
preallocated ring, and `AVTiming` reads onsets on the main thread when
`ROC_AV_TIMING=1` or a spec's `(mark-av-timing)` is active and emits
`audio_clicks` rows from the main thread. The offset of a flash from its
click is then a query, and the spec expectations `expect-av-offset` and
`expect-frame-pacing` keep reading the ring as they do now.

Both tables are macOS additions to the schema. `metadata` records them in
`platform_tables`, and each has a `measurement_status` row. A new query,
`frames.sql` (and `Frames` tag in `cli/Observe.roc`), reports per surface:
frames, skipped frames, percentiles of frame interval, draw time and GPU
time, the presented time less the target, and the 20 latest-presented frames
with the turn that overlapped each. The exit summary gains a `frames` line.

`ROC_SURFACE_TIMING` and `ROC_AV_TIMING` keep printing. They are live
feedback while tuning a shader, and a capture is read afterwards.

## Modelling

Quint: `models/frame_records.qnt` (`module frame_records_rules`, `const` bounds,
`step = any { nondet ... }` without `lastAction`, `allInvariants`) models one
Metal frame's record against the two handlers it waits for. Its state per frame
is drawn, presented or not, GPU time known or not, and written or not, plus
the surface's place (live, retired) and the session's phase. The actions carry
the host's names: `frame`, `skippedFrame`, `presented`, `gpu`, `retire` (the
surface or its `Host` goes, as on reload) and `stop`. The handlers may arrive
in either order, after the surface retired, or never. The invariants:

- every frame drawn while recording gets exactly one row;
- a row is written when both facts are in, or at `retire` or `stop` with
  NULL for the missing one, so no frame is left pending;
- a handler that arrives after its frame's row changes nothing;
- no row is written after `stop`.

Witness runs worth keeping: `gpuBeforePresentedTest`,
`reloadWithFramesInFlightTest` and `stopWithFramesInFlightTest`.

Metal calls the two handlers on its own threads, so this machine is also
validated from real runs:

1. The host records `frame`, `skippedFrame`, `presented`, `gpu` and `retire`
   on the main thread, and `presentedPosted` and `gpuPosted` on Metal's
   handler thread before each hops.
2. Each handler is split into its posted and its delivered action.
   Metal's handler threads may wait under `lossless`, and so may the frame
   callback, which runs on the main thread: a frame is then late, and
   `skippedFrame` keeps its one meaning, a frame the GPU was behind for.
3. The model takes the number of frames in flight as a constant and
   defines `restore` and `matches`. Arguments are the frame's id and the
   surface's number.
4. Captures come from the Metal specs of the fixture `tests/apps/surface`
   and from those of Music (`examples/starter`),
   on a Mac with a Metal device, and from a threaded case in `host/tests/`
   that stands in for the handlers elsewhere. The host
test, `host/tests/FrameRecordsModelTests.swift`, drives the frame bookkeeping
through the same actions with no Metal device.

roc-star: none. This issue adds no Roc.

## Tests

The check records the surface fixture's `bands-metal` spec (`tests/apps/surface`),
which draws stepped frames, and asserts with `sqlite3` that `surface_frames`
has a row for each frame the spec stepped, and the `bands` spec the same
with `renderer = 'core-graphics'` and NULL `gpu_ns`. A Mac without a Metal
device draws both with Core Graphics, so the check asserts the renderer only
for `bands`. `frames.sql` runs against both under `dqs_dml off` and
`dqs_ddl off`. The specs step the frame clock themselves, so no display
refresh, GPU or audio device is needed. `audio_clicks` rows need real audio
output and are verified by hand, as the `av-sync` spec is today.

## Documentation

- `docs/captures.adoc` gains `surface_frames` and `audio_clicks`
  (reference). It says that a Core Graphics frame has no presented time,
  and that `presented_ns` is NULL for a frame whose handler had not
  arrived when the app quit.
- `docs/observatory.adoc` gains "Check frame pacing" (how-to), written
  against Music (`examples/starter`): record a song and read the `frames`
  query.
- `docs/test.adoc`, "Measure audio/visual sync" (how-to), points at the
  `frames` query.
- `docs/architecture-media.adoc`, "Frames" (explanation), says where a
  frame's record is taken. A Mermaid sequence diagram shows one Metal
  frame: drawn on the main thread, its two handlers arriving on Metal's
  threads in either order, and each hopping back.
- `docs/conventions.adoc`, "The models" (reference): `models/frame_records.qnt`, validated from captures.
- Release notes: "A capture records every surface frame, with Metal's
  presented and GPU times."

## Examples

Music (`examples/starter`, the player with a visualizer that `macos.roc
init` writes) is the subject of the how-to. No app's code changes, and
nothing is added to a README.

## Decisions

- **Record surface labels**: Record `surface_frames.surface` (truncated at 128 UTF-8 bytes), matching `worker_jobs.task`; labels are author-defined identifiers rather than user input.
- **Portable table and column names**: Name `surface_frames` and columns such as `renderer` and `gpu_ns` without Metal-specific identifiers so a future Direct3D surface on Windows can share `frames.sql`.

## Acceptance Criteria

- [ ] `FrameLink.fire` (`host/drawing/Drawing.swift`) records `paint` ticks with `paint_ns`; Core Graphics and Metal frames write `surface_frames` rows (clamping invalid `gpu_ns` / `presented_ns` to `NULL`, flushing pending Metal frames on `retire` or `stop`).
- [ ] `AVTiming` (`host/audio/AVTiming.swift`) emits `audio_clicks` on the main thread when `ROC_AV_TIMING=1` or `(mark-av-timing)` is active, with zero allocation, locks, or `Observe` calls on the `AURenderCallback` audio thread.
- [ ] `observatory/queries/frames.sql` and `cli/Observe.roc` (`Frames` query tag) report per-surface percentiles and turn joins, passing `dqs_dml off` / `dqs_ddl off`, and `ObserveSummary` adds the `frames` exit summary line.
- [ ] `models/frame_records.qnt` passes `quint parse`, `quint typecheck`, `quint test` (`gpuBeforePresentedTest`, `reloadWithFramesInFlightTest`, `stopWithFramesInFlightTest`), and `quint run --invariant=allInvariants --mbt`; `host/tests/FrameRecordsModelTests.swift` replays traces and `blueprint run check -- models` validates real Metal/threaded captures.
- [ ] `examples` stage verifies `tests/apps/surface` `bands` (`core-graphics`, `NULL` `gpu_ns`) and `bands-metal` write one `surface_frames` row per stepped frame and run `frames.sql` cleanly.
- [ ] `docs/captures.adoc`, `docs/observatory.adoc`, `docs/test.adoc`, `docs/architecture-media.adoc`, and `docs/conventions.adoc` are updated and pass `blueprint run check -- manual` and `blueprint run docs`.

## References

- This repository: `host/audio/AVTiming.swift` (the ring and the offsets),
  `docs/architecture-media.adoc` ("Frames", "Drawing surfaces"), `docs/test.adoc`
  ("Measure audio/visual sync").
- Windows precedent: `host/src/window/recording.rs` (`TickKind::Paint`,
  `paint_ns`); `host/src/observe/schema.sql` (`ticks`).
- https://developer.apple.com/documentation/quartzcore/cametaldrawable/addpresentedhandler(_:)
- https://developer.apple.com/documentation/metal/mtlcommandbuffer/gpustarttime
- https://developer.apple.com/documentation/quartzcore/cadisplaylink/targettimestamp
