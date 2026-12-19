---
title: Record surface frames and audio/visual timing in a capture
area: observatory
kind: feature
size: M
depends_on: ["Record ticks and turns to a SQLite capture with ROC_HOST_OBSERVE", "Check host state machines with Quint models in the gate", "Unit-test the Swift host in the check gate", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [models/frame_records.qnt (new), host/tests/FrameRecordsModelTests.swift (new), host/Drawing.swift, host/SurfaceMetal.swift, host/AVTiming.swift, host/AudioAnalysis.swift, host/Observe.swift, host/ObserveWriter.swift, host/ObserveSchema.swift, host/ObserveSummary.swift, observatory/queries/frames.sql (new), docs/observatory.adoc, docs/captures.adoc, docs/test.adoc, docs/architecture-media.adoc]
---

An author of an app with a drawing surface can see every frame of a session
afterwards: when its display refresh fired, how long the main thread spent
drawing it, when Metal presented it, how long the GPU took and whether it
was skipped. Today these facts exist only as text on standard error.
`ROC_SURFACE_TIMING=1` prints the mean and worst GPU time every 2 seconds
(`host/SurfaceMetal.swift:692-706`), and `ROC_AV_TIMING=1` keeps the last
4,096 frames in a ring and prints a summary every 5 seconds
(`host/AVTiming.swift:28-35`). Neither can be joined to the turn that was
running when a frame was late.

## Host work

A display-paced frame starts in `FrameLink.fire` on the main thread
(`host/Drawing.swift:1268`), which calls each surface's `tick`
(`host/Drawing.swift:640`). When a capture records:

- Each `fire` is a tick of kind `paint`, and its duration fills `paint_ns`.
  This is the one place the host itself paints, so the Windows meaning of a
  `paint` tick holds. A turn that runs inside a frame (a `frame` event the
  app subscribed to) nests in it as any turn does.
- Each frame a surface draws writes one row to a new table,
  `surface_frames`, at `standard` detail.

| Column | Holds |
|---|---|
| `tick_id` | the `paint` tick it was drawn in |
| `surface` | the surface's label |
| `renderer` | `metal` or `core-graphics` |
| `refresh_ns`, `target_ns` | the display link's `timestamp` and `targetTimestamp` |
| `drawn_for_ns` | the time the scene was drawn for |
| `draw_ns` | main-thread time spent drawing or encoding it |
| `presented_ns` | when Metal presented it; NULL for Core Graphics and for a frame never presented |
| `gpu_ns` | GPU time; NULL for Core Graphics |
| `skipped` | 0 for a drawn frame, 1 when the GPU was too far behind |

The row is written when the frame is complete. A Core Graphics frame is
complete when `tick` returns. A Metal frame's presented time and GPU time
arrive in handlers that already hop to the main thread
(`host/SurfaceMetal.swift:650-675`), so its row is written from the later of
the two, or as skipped when `frame` returns false
(`host/Drawing.swift:766`). A frame still waiting when its surface goes or
the capture stops is written then, with NULL for what never arrived. No record is taken on a Metal callback thread or
on the audio render thread.

The times share the recorder's clock without conversion. The display link,
Core Audio's host times and `ProcessInfo.systemUptime` are one clock
(`docs/architecture.adoc`, "Frames"), and `CLOCK_UPTIME_RAW` is that clock
in nanoseconds.

For audio/visual sync the capture gains a second table, `audio_clicks`: one
row per click onset the analysis found, with the time it was heard (the
render stamp's host time plus the click's place in its buffer plus the
output latency, as `AVTiming` computes it today) and the output latency
used. Rows are written on the main thread when `AVTiming` reads the onsets,
only while `ROC_AV_TIMING=1` or a spec's `(mark-av-timing)` has turned the
measurement on, because finding onsets costs analysis work a normal run
does not do. The offset of a flash from its click is then a query, and the
spec expectations `expect-av-offset` and `expect-frame-pacing` keep reading
the ring as they do now.

Both tables are macOS additions to the schema. `metadata` records them in
`platform_tables`, and each has a `measurement_status` row. A new query,
`frames.sql`, reports per surface: frames, skipped frames, percentiles of
frame interval, draw time and GPU time, the presented time less the target,
and the 20 latest-presented frames with the turn that overlapped each. The
exit summary gains a `frames` line.

`ROC_SURFACE_TIMING` and `ROC_AV_TIMING` keep printing. They are live
feedback while tuning a shader, and a capture is read afterwards.

## Modelling

Quint: `models/frame_records.qnt` models one Metal frame's record against
the two handlers it waits for. Its state per frame is drawn, presented or
not, GPU time known or not, and written or not, plus the surface's place
(live, retired) and the session's phase. The actions carry the host's
names: `frame`, `skippedFrame`, `presented`, `gpu`, `retire` (the surface
or its `Host` goes, as on reload) and `stop`. The handlers may arrive in
either order, after the surface retired, or never. Its `step` calls each
action directly inside `any { … }`. The invariants:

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

The check records the surface fixture's `bands-metal` spec (`examples/visualizer`
today, `tests/apps/surface` once it moves), which draws stepped
frames, and asserts with `sqlite3` that `surface_frames` has a row for each
frame the spec stepped, and the `bands` spec the same with `renderer =
'core-graphics'` and NULL `gpu_ns`. A Mac without a Metal device draws both
with Core Graphics, so the check asserts the renderer only for `bands`.
`frames.sql` runs against both. The specs step the frame clock themselves,
so no display refresh, GPU or audio device is needed. `audio_clicks` rows
need real audio output and are verified by hand, as the `av-sync` spec is
today.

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
- Release notes: "A capture records every surface frame, with Metal's
  presented and GPU times."

## Examples

Music (`examples/starter`, the player with a visualizer that `macos.roc
init` writes) is the subject of the how-to. No app's code changes, and
nothing is added to a README.

## Open questions

- A surface's label is text the app's author wrote, like a worker task's
  name. Recommendation: record it. It names a part of the app, holds
  nothing a user typed, and the rows are unreadable without it.
- Should the Windows capture gain `surface_frames` too? That is a question
  for the Windows platform. Recommendation: name the table and columns
  here without Metal in them (`renderer`, `gpu_ns`), so the same shape fits
  a Direct3D surface later.

## References

- This repository: `host/AVTiming.swift` (the ring and the offsets),
  `docs/architecture.adoc` ("Frames", "Renderers"), `docs/apps.adoc` today
  ("Measure audio/visual sync").
- Windows precedent: `host/src/window/recording.rs` (`TickKind::Paint`,
  `paint_ns`); `host/src/observe/schema.sql` (`ticks`).
- https://developer.apple.com/documentation/quartzcore/cametaldrawable/addpresentedhandler(_:)
- https://developer.apple.com/documentation/metal/mtlcommandbuffer/gpustarttime
- https://developer.apple.com/documentation/quartzcore/cadisplaylink/targettimestamp
