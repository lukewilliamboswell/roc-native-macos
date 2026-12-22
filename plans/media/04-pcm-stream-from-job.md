---
title: Stream PCM samples from a worker job to the audio output
area: media
kind: feature
size: L
depends_on: [Let an app list the audio outputs and choose one, Let a worker job wait without holding a pool slot, "Give a job's handles kinds, caps and a close when the job ends", "Split Workers.swift so a hosted effect family is one file", "Stream updates from a worker task to the page", "Move about, gallery, player and visualizer to tests/apps as fixtures", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites, "Count the work of each request in the capture"]
needs_roc_signals_release: no
touches: [platform/Audio.roc, platform/AudioHost.roc (new), platform/main.roc, glue/SwiftGlue.roc, host/RocGlueCore.swift, host/RocGlueAudio.swift, host/roc_swift_abi.h, host/audio/AudioPcm.swift (new), host/zig/src/audio.zig (new), host/workers/, host/driver/AudioScript.swift, host/interfaces.json, host/tests/PcmStreamModelTests.swift (new), models/pcm_stream.qnt, tests/star/audio/, docs/services.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/architecture-services.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/releasing.adoc, docs/search-config.tsv, docs/releases/, tests/apps/audio]
---

An app can generate sound in Roc, as a synth or a metronome does, and hear it: a worker job opens a stream and writes blocks of samples, and the host plays them. Today `Audio` plays only files (`platform/Audio.roc`), and a job cannot stream live synthesized samples to hardware. Windows has this as `Audio.open_pcm!`.

## Proposed API

```roc
## A stream's format and output. Sample rates from 8,000 to 192,000 Hz.
PcmProps := {
	sample_rate : U32 ?? 48_000,
	channels : [Mono, Stereo] ?? Stereo,
	route : Route ?? SystemDefault,
}

## Why a stream did not open. `NotGranted`: the app left out `Grants.audio`.
## `TooManyStreams`: the app already has 4 open.
StreamError : [WrongContext, NotGranted, InvalidFormat, TooManyStreams, OutputUnavailable]

## Why a write stopped. `IncompleteFrame`: a stereo block with an odd
## number of samples. `OutputLost`: the stream's device went away.
WriteError : [Closed, OutputLost, IncompleteFrame, WrongContext]

## A stream a job writes to. It belongs to the job that opened it: when
## the job ends, is cancelled or crashes, what is still queued is dropped
## and the output is released.
PcmStream :: { ... }.{

	## Queue interleaved samples, left first for stereo. Finite values clamp
	## to -1..1, and non-finite floats (NaN/Inf) play as 0. The ring holds
	## 125 ms; when full the job waits here until playback makes room, while
	## other jobs run.
	write_samples! : PcmStream, List(F32) => Try({}, WriteError)

	## Wait until everything queued has played, then close the stream.
	finish! : PcmStream => Try({}, WriteError)

	to_inspect : PcmStream -> Str
}

## In a worker task's job: open a stream on the chosen output (requires `Grants.audio`).
open_pcm! : PcmProps => Try(PcmStream, StreamError)
```

```roc
tone : Worker.Task({ hz : F32 }, {}, [StreamFailed(Audio.StreamError), WriteFailed(Audio.WriteError)])
tone = Worker.task({
	name: "example.org/synth/tone",
	run!: |{ hz }| {
		stream = Audio.open_pcm!({ channels: Mono }) ? StreamFailed
		stream.write_samples!(sine(hz, 48_000)) ? WriteFailed
		stream.finish!() ? WriteFailed
	},
})
```

The names and 125 ms ring follow Windows (`platform/Audio.roc:148-175` in `roc-native-windows`) with three refinements: `open_pcm!` returns `NotGranted` (`253`) when `Grants.audio` is absent from `grants` (consistent with `Grants.audio` from M3), `finish!` drains the ring before closing so the final 125 ms is not cut off, and `TooManyStreams` / `OutputLost` replace `Refused` / `DeviceLost` to match macOS `Audio`.

## Host work

*Hosted functions (`AudioHost` + Zig).* A new unexposed module, `platform/AudioHost.roc`, binds `open!` (`roc_audio_open`), `boxed! : U64 => Box(U64)` (`roc_audio_boxed`), `write!` (`roc_audio_write`), and `finish!` (`roc_audio_finish`) in `platform/main.roc`'s `hosted` block; only `platform/Audio.roc` imports it. Because `glue/SwiftGlue.roc` cannot return a `RocBox` inside `List(U8)` or a `RocRecord`, `open!` returns encoded status/token bytes (`List(U8)`) and, on success, `platform/Audio.roc` calls `AudioHost.boxed!(token)` to wrap the minted `HandleKind.audio = 80` handle into `Box(U64)`. Closing needs no hosted close function: dropping the `Box(U64)` triggers `roc_dealloc`, retiring the slot in `HandleTable` so `HostResource.close()` runs at the next hosted call, job exit, or teardown. Because `write!` and `finish!` park via `zl_event_wait`, `AudioHost` joins the Zig-defined module list in `glue/SwiftGlue.roc` (`host/roc_swift_abi.h` declares all four C functions and the split glue `host/RocGlueCore.swift` / `host/RocGlueAudio.swift` excludes them from `RocHostedFunctions`), implemented in `host/zig/src/audio.zig`. Each function checks `WorkerContext.job` and returns `WrongContext` (`254`) on the page or inside `prepare!`. `open!` checks `GrantTable` (`Grants.audio`), returning `NotGranted` (`253`) before checking format or allocating anything if `Grants.audio` was not granted.

*Lock-free SPSC ring and render thread rules.* Each stream preallocates one C/Zig-allocated state struct holding both its lock-free single-producer, single-consumer PCM ring buffer of `ceil(sample_rate * 0.125)` frames (`sample_rate` in `8_000...192_000`, `channels` in `{1, 2}`, max `24_000 * 2 = 48_000` `Float`s = `192 KiB`) and its fixed lock-free trace ring, using C11/Zig `_Atomic` `head` (render consumer) and `tail` (job producer) indices so no `os_unfair_lock`, `Mutex`, or Swift concurrency symbol is ever touched on Core Audio's realtime render thread. Construct `AVAudioSourceNodeRenderBlock` in a `nonisolated static` factory taking **only** an `UnsafeMutableRawPointer` to that C/Zig-allocated SPSC ring + trace ring state, whose body calls a C/Zig function (`zl_audio_pcm_render`) directly. This guarantees zero Swift class captures, zero ARC retain/release, zero locks or allocations, and zero Swift 6 `@MainActor` `swift_task_isCurrentExecutor` traps (`exit 133`) on Core Audio's render thread. The `AVAudioSourceNode` render block runs at `streamFormat` into `engine.mainMixerNode` (which handles hardware sample-rate and channel-count conversion automatically), **never** blocks, locks, allocates, calls AVFAudio/ObjC methods, calls `zl_event_set`, or calls `Observe`. On ring underrun (fewer frames available than requested), `zl_audio_pcm_render` copies available frames and zero-fills the remainder (`0.0` silence), recording the underrun count into the preallocated lock-free trace ring drained by the stream queue's timer. That timer exists only while a capture records transitions. Two plain atomic totals beside the ring, silent frames and renders, are always kept and cost one addition each.

*A stream nobody writes to.* An engine that renders silence wakes the audio hardware for nothing. When the ring has been empty for 2 seconds, the stream's queue pauses the engine, and the next write starts it again. One timer on that queue does this: it is set for when the queued frames end plus 2 seconds, and when it fires it reads the last write's time and sets itself again if there was one.

*Backpressure, parking, and hot-unplug.* `write_samples!` validates `samples.count % channels == 0` (`IncompleteFrame` otherwise), sanitizes `!s.isFinite -> 0.0` and clamps finite samples to `-1.0...1.0`. `write!` pins the stream slot (`HandleKind.audio = 80`, cap `4` per job and `4` per app), copies what fits into the SPSC ring via `host/audio/AudioPcm.swift` (which returns immediately before any park), and while samples remain it waits once for the room it needs. The wait is a deadline on the event, computed from the rate: the time until half the ring is free, or until the rest fits if that is sooner, and at least 10 ms. So a full ring wakes the writer about 16 times a second, once for each 62 ms of sound, and the render thread signals nobody. Playback that stalls only makes it look again after the same time. A parked job holds no executor and may resume on any executor, still single-producer because a job executes in one place at a time. Only the stream's dedicated serial `DispatchQueue` calls `zl_event_set(event)` when the routed device is unplugged (`kAudioHardwarePropertyDevices` / `AVAudioEngineConfigurationChange`): if `route == Device({ uid })` and that UID disappeared (or `SystemDefault` with no remaining output device), the queue marks the stream lost and wakes `event` so `write_samples!` / `finish!` returns `OutputLost` (sticky event ensures no lost wake). If `route == SystemDefault` and another output device exists, the stream's queue reconnects and restarts the `AVAudioEngine` onto the new default. When a job is stopped (`_longjmp`), `zl_event_wait` returns `1` and Zig unwinds immediately to the guard. `finish!` waits for the time that the queued frames take to play, and again only if some remain, until `head == tail` or `deviceLost`.

*Ownership and safe teardown.* Each stream owns a serial `DispatchQueue` (never `@MainActor`). `open!` validates format, grant, route, and cap (`4`), allocates the C/Zig SPSC + trace ring state and `zl_event`, starts the trace-drain `DispatchSourceTimer` on the stream's serial queue (capturing `[weak self]` or raw state, never a strong `self` reference), and dispatches `engine.start()` onto the stream's queue. When Roc drops the `Box(U64)` (`roc_dealloc`), or on job end/stop/fault/`teardownWorkers`, `HostResource.close()` marks the stream closing and dispatches teardown onto the stream's serial queue: cancel the trace-drain `DispatchSourceTimer` (draining any remaining trace entries), remove route/configuration observers, and call `engine.stop()` **before** freeing either the SPSC ring, the trace ring, or `zl_event`. Because both the timer cancellation and `engine.stop()` complete on that serial queue prior to deallocation, neither the Core Audio render callback nor a pending timer firing can ever read freed memory. `close()` itself returns synchronously without blocking the executor/unwinding thread.

*Long-lived tasks and catalog.* Streams may run in tasks with no timeout (`workers/06`, `Stream updates from a worker task to the page`). `AVAudioSourceNode` (`_OBJC_CLASS_$_AVAudioSourceNode`) joins `AVFAudio` in `host/interfaces.json` with Apple docs as evidence.

## Modelling

*Quint.* `models/pcm_stream.qnt` (`module pcm_stream_rules`, `const` bounds, `step = any { nondet ... }` without `lastAction`, `allInvariants`) models a stream across its job, render thread, and serial queue. State: `framesWritten`, `framesRendered`, writer (`idle`, `copying`, `parked`), stream (`open`, `finishing`, `closed`), engine (`stopped`, `running`), job (`running`, `stopping`, `ended`), device (`present`, `lost`), and `openStreams`. Actions: `open`, `engineStarted`, `enginePaused`, `write`, `waitForRoom`, `resume`, `renderPosted`, `finish`, `drained`, `close`, `engineStopped`, `stopJob`, `jobEnded`, and `deviceLost`. Invariants:

- samples play in FIFO order, each once, and ring fill stays in `0...RING_CAP`;
- render never blocks: `renderPosted` is enabled whenever engine runs, and underrun plays silence without advancing `head` past `tail`;
- parked writer wakes on stop, `deviceLost`, or its deadline, and a deadline is never longer than the ring;
- a stream with frames queued has a running engine, and a paused one starts at the next write;
- `deviceLost` before `waitForRoom` is sticky and wakes immediately;
- no samples copy while parked;
- `finish` returns only when drained or `deviceLost`;
- trace-drain timer cancels and engine stops once before the SPSC ring and trace ring are freed;
- at most `MAX_STREAMS = 4` open (`TooManyStreams` on 5th).

Witnesses: `stopWhileParkedForRoomTest`, `deviceLostBeforeParkTest`, `deviceLostDuringFinishTest`, `jobEndsWithSamplesQueuedTest`, `writeRacesPauseTest`, and `crashAfterOpenTest`. `host/tests/PcmStreamModelTests.swift` replays traces against the real SPSC ring and stream state (and TSan runs the two-thread ring test).

Capture validation (`ROC_HOST_OBSERVE=lossless`):
1. Executors record `open`, `write`, `waitForRoom`, `resume`, `finish`, `drained`, and `close` (or whichever thread runs `discard`). The stream's serial queue drains the lock-free render-record ring and records `renderPosted`, `engineStarted`, `engineStopped`, and `deviceLost`. `@MainActor` records `stopJob` and `jobEnded`.
2. The render callback never calls `Observe`; it pushes `{ framesTaken, silenceFrames }` into a fixed SPSC record ring drained by the stream's queue (any overflow sets `gaps` / partial capture so the validator flags it). `open`/`close` pair with `engineStarted`/`engineStopped`; `deviceLost` splits with `resume`.
3. `const` bounds cover `RING_CAP` and `MAX_STREAMS = 4`, with `restore` and `matches`.
4. Captures come from `tests/apps/audio` PCM specs (offline `(render MS)`) and a threaded `host/tests/` test driving the render block from a background thread every 10 ms.

*roc-star.* `tests/star/audio/correctness.roc`: `PcmProps` outside `8_000..192_000` Hz rejects as `InvalidFormat` before hosted calls; stereo odd-length block rejects as `IncompleteFrame`; float block serialization round-trips bit-for-bit; error bytes (`253`, `254`, etc.) map cleanly; `PcmStream.to_inspect` returns an opaque summary without exposing raw handle tokens. `tests/star/audio/perf.roc` encodes `480..480_000` samples with `max_growth: Linear`.

## Tests

Under `(audio-clock manual)`, `(render MS)` pulls offline PCM chunks cleanly and sets the writer's event after it, because there is no real playback to time (`Tests` wait for the job to fill the ring or finish so runs are deterministic) and `(expect-tone HZ DBFS)` verifies pitch and level. `tests/apps/audio` adds a tone screen and specs covering: accurate pitch/level, parking for room while `(expect-workers :waiting 1)` holds, stop while parked leaving silence, 5th stream `TooManyStreams`, missing `Grants.audio` answering `NotGranted`, page/prep call answering `WrongContext`, and simulated device unplug answering `OutputLost`.

## Documentation

- `docs/services.adoc`, "Audio" (reference): `PcmProps`, `PcmStream` (`write_samples!`, `finish!`, `to_inspect`), `open_pcm!`, `Grants.audio`, `NotGranted` (`253`), `WrongContext` (`254`), `8..192 kHz`, 125 ms ring, clipping/`NaN -> 0`, and 4-stream limit. "Workers": update "What a job may do" for PCM streaming.
- `docs/media.adoc` gains "Generate sound in a worker job" (how-to) quoting `tests/apps/audio`.
- `docs/architecture-media.adoc`, "Audio": SPSC + trace ring, `nonisolated static` `AVAudioSourceNodeRenderBlock` calling `zl_audio_pcm_render`, render-thread rules, timer + `engine.stop()` teardown order, and Mermaid sequence diagram. `docs/architecture-services.adoc`, "Workers", "Hosted effects": `AudioHost` functions, `NotGranted`/`WrongContext`, and Zig parking.
- `docs/specs.adoc`, "Drawing surfaces and audio": `(render MS)` pulling PCM streams.
- `docs/wire-numbers.adoc`: `roc_audio_` prefix and `HandleKind` `80`. `docs/search-config.tsv`: `open_pcm!`, `write_samples!`, `finish!`. `docs/releasing.adoc`: manual lossless capture check on real hardware.
- Release notes: "A worker job can play generated sound: `Audio.open_pcm!` opens a stream and `write_samples!` queues samples."

## Examples

Ships with the tone screen in `tests/apps/audio` (example set remains closed).

## Decisions

- **Require `Grants.audio` for `open_pcm!` (`NotGranted` 253)**: Align `open_pcm!` with the rest of `Audio` behind `Grants.audio`, returning `NotGranted` (byte `253`) when omitted and `WrongContext` (`254`) off a task job.
- **Keep PCM streams independent of `Audio` session EQ, Volume, and `audio.*` taps**: Avoid tearing down active streams when the music session rebuilds its graph on `Load`.
- **Construct `AVAudioSourceNodeRenderBlock` in a `nonisolated static` factory over a C/Zig `UnsafeMutableRawPointer`**: Pass only the raw pointer to the C/Zig-allocated SPSC + trace ring state and invoke `zl_audio_pcm_render` directly, guaranteeing zero Swift class captures, zero ARC retain/release, zero `os_unfair_lock`, and zero Swift 6 `@MainActor` `swift_task_isCurrentExecutor` (`exit 133`) traps on Core Audio's render thread.
- **Cancel the trace-drain timer and stop `AVAudioEngine` before freeing ring memory**: Run `[weak self]` `DispatchSourceTimer` cancellation and `engine.stop()` on the stream's serial queue before freeing either the SPSC ring or the trace ring, eliminating teardown races between the render thread, the drain timer, and deallocation.

## Performance

- **What can grow:** Sample rate, channels, samples a write, streams (up to 4) and playing time. The page's work and the stream's memory must not grow with any of them over time.
- **Record:** The tone specs of `tests/apps/audio`, the roc-star suite `tests/star/audio/perf.roc`, and a scenario in `bench/app` that plays in writes of 480, 4,800 and 48,000 samples.
- **Expected cost:** No page turns while a stream plays. Samples are copied once into the ring, with no host allocation for each write and none on the render thread. A full ring parks the writer for the time that playback needs to make room, about 16 wakes for each second of sound, whatever the size of a write. A stream nobody writes to pauses, and costs nothing.
- **Look for:** A wake that finds too little room and waits again. The trace timer running with no recording. Silence rendered in the middle of a sound.
- **Queries:** `workers`, `allocations`, `resources` and `transitions` (`waitForRoom`, `resume`, `renderPosted` with its silent frames). `request_work` of the job gains `pcm-wait` (each wake of a parked write), `pcm-frames` and `pcm-silent-frames`, handed over when the stream closes. `expect-work` bounds them in the tone specs.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `platform/Audio.roc` and `platform/AudioHost.roc` expose `PcmProps`, `StreamError` (with `NotGranted`, `WrongContext`), `WriteError`, `PcmStream` (including `to_inspect`), `open_pcm!`, `write_samples!`, and `finish!`, with `AudioHost` (`open!`, `boxed!`, `write!`, `finish!`, no `close!`) in `glue/SwiftGlue.roc` (`roc_audio_*` and `HandleKind` `80` in `docs/wire-numbers.adoc`).
- [ ] `host/zig/src/audio.zig` and `host/audio/AudioPcm.swift` implement lock-free `_Atomic` SPSC + trace ring state, construct `AVAudioSourceNodeRenderBlock` in a `nonisolated static` factory taking only `UnsafeMutableRawPointer` and calling `zl_audio_pcm_render` directly (zero Swift class captures, ARC traffic, locks, allocations, `Observe` calls, or `@MainActor` executor traps on Core Audio's render thread), enforce `Grants.audio` (`253`) and `WrongContext` (`254`), park for the time playback needs to make room (no fixed poll), pause the engine of a stream nobody writes to, handle hot-unplug `OutputLost`, and cancel the `[weak self]` trace-drain `DispatchSourceTimer` plus call `engine.stop()` on the stream's serial queue before freeing either the SPSC ring, trace ring, or `zl_event`.
- [ ] `models/pcm_stream.qnt` passes `quint parse`, `quint typecheck`, `quint test` (all 6 witnesses), and `quint run --invariant=allInvariants --mbt`; `host/tests/PcmStreamModelTests.swift` passes plain, ASan, and TSan runs; `blueprint run check -- models` passes.
- [ ] `tests/star/audio/{correctness,perf}.roc` and `tests/apps/audio` PCM specs pass; `AVAudioSourceNode` is cataloged in `host/interfaces.json`.
- [ ] `docs/services.adoc`, `docs/media.adoc`, `docs/architecture-media.adoc`, `docs/architecture-services.adoc`, `docs/specs.adoc`, `docs/wire-numbers.adoc`, `docs/releasing.adoc`, and `docs/search-config.tsv` are updated and pass `blueprint run check` and `blueprint run docs`.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent: `platform/Audio.roc:148-175` (`PcmProps`, `PcmStream`, `open_pcm!`), `host/src/effects/audio/pcm.rs`, `docs/architecture.adoc` ("Effects that wait", "Playback and system measurements") in `roc-native-windows`.
- https://developer.apple.com/documentation/avfaudio/avaudiosourcenode
- https://developer.apple.com/documentation/avfaudio/avaudiosourcenoderenderblock
