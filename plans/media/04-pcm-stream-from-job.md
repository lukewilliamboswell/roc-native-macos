---
title: Stream PCM samples from a worker job to the audio output
area: media
kind: feature
size: L
depends_on: [Let an app list the audio outputs and choose one, Let a worker job wait without holding a pool slot, "Give a job's handles kinds, caps and a close when the job ends", "Move about, gallery, player and visualizer to tests/apps as fixtures", Check host state machines with Quint models in the gate, Validate logs of real host runs against the Quint models, Check pure Roc with roc-star correctness and performance suites]
needs_roc_signals_release: no
touches: [platform/Audio.roc, platform/AudioHost.roc, platform/main.roc, glue/SwiftGlue.roc, host/RocGlue.swift, host/roc_swift_abi.h, host/AudioPcm.swift, host/zig/src/audio.zig, host/Workers.swift, host/AudioScript.swift, host/interfaces.json, host/tests/, models/pcm_stream.qnt, tests/star/audio/, docs/ui.adoc, docs/media.adoc, docs/architecture-media.adoc, docs/architecture-services.adoc, docs/specs.adoc, docs/wire-numbers.adoc, docs/releasing.adoc, tests/apps/audio]
---

An app can generate sound in Roc, as a synth or a metronome does, and hear it: a worker job opens a stream and writes blocks of samples, and the host plays them. Today `Audio` plays only files, a `File` handle or a packaged asset (`platform/Audio.roc:65-80`), and a job can call nothing but the seven file effects of `platform/Hosted.roc` (`:24-62`); the manual says a job "cannot wait for a timer, an event or the network" (`docs/ui.adoc:818`). Windows has this as `Audio.open_pcm!`.

## Proposed API

```roc
## A stream's format and output. Sample rates from 8,000 to 192,000 Hz.
PcmProps := {
	sample_rate : U32 ?? 48_000,
	channels : [Mono, Stereo] ?? Stereo,
	route : Route ?? SystemDefault,
}

## Why a stream did not open. `TooManyStreams`: the app has 4 open.
StreamError : [WrongContext, InvalidFormat, TooManyStreams, OutputUnavailable]

## Why a write stopped. `IncompleteFrame`: a stereo block with an odd
## number of samples. `OutputLost`: the stream's device went away.
WriteError : [Closed, OutputLost, IncompleteFrame, WrongContext]

## A stream a job writes to. It belongs to the job that opened it: when
## the job ends, is cancelled or crashes, what is still queued is dropped
## and the output is released.
PcmStream :: { ... }.{

	## Queue interleaved samples, left first for stereo. A value outside
	## -1 to 1 is clipped, and one that is not a number plays as 0. The
	## queue holds 125 ms; when it is full the job waits here until
	## playback makes room, and other jobs run while it waits.
	write_samples! : PcmStream, List(F32) => Try({}, WriteError)

	## Wait until everything queued has played, then close the stream.
	finish! : PcmStream => Try({}, WriteError)
}

## In a worker task's job: open a stream on the chosen output.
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

The names and the 125 ms queue are Windows' (`platform/Audio.roc:148-175` there). Three things differ. There is no `NotGranted`: audio playback takes no grant here ("Add Grants and refuse services an app did not declare"). `finish!` is new: on both platforms dropping the handle discards what is queued, so without it a job that returns after its last write loses up to 125 ms of sound. Windows' `Refused` is `TooManyStreams` here, so the tag says what went wrong, and its `DeviceLost` is `OutputLost`, to match `Audio.Event`.

## Host work

*Hosted functions.* A new module, `platform/AudioHost.roc`, binds `open!`, `write!`, `finish!` and `close!` in `platform/main.roc`'s `hosted` block beside the `roc_task_*` functions (`platform/main.roc:39-46`); only `platform/Audio.roc` imports it, as Windows keeps each feature's hosted functions apart. Two of the four park, and a hosted function that parks is written in Zig ("Let a worker job wait without holding a pool slot"). So `AudioHost` joins the list in `glue/SwiftGlue.roc` of hosted modules the Zig runtime defines: `blueprint run build -- glue` declares the four symbols in `host/roc_swift_abi.h` and leaves them out of `RocHostedFunctions`, and `host/zig/src/audio.zig` defines them. Each one refuses with `WrongContext` on the page's instance, where the file effects are a contract error.

*The output.* Each stream has its own `AVAudioEngine` with one `AVAudioSourceNode` into the main mixer, in float at the stream's rate; the mixer converts to the device's. The source node's render block runs on Core Audio's render thread and copies from a preallocated single-producer, single-consumer ring of 125 ms. It takes no lock, allocates nothing and calls nothing of AVFAudio's, the rules the measuring tap already follows (`docs/architecture.adoc`, "Audio", Analysis). An empty ring plays silence. `AVAudioSourceNode` is one new class symbol in the AVFAudio entry of `host/interfaces.json`, with Apple's pages under References as its evidence; no library is new.

*The wait.* `write!` pins the stream's slot in the job's handle table, then asks a Swift function in `host/AudioPcm.swift` to copy what fits into the ring. That function returns at once, so no Swift frame of a hosted function is on the job's stack at a park. While samples are left over, `write!` parks with `zl_event_wait(event, 2)` and copies again when the wait returns. A parked job holds no executor, so other jobs run in those two milliseconds, and it may resume on another executor thread. The ring still has one writer, because a job is in one place at a time.

The render callback sets no event. Nothing shows that `zl_event_set` is safe to call on a realtime thread, so room is found by the writer's next look and is never announced. One thing sets a stream's event: the stream's queue, when the device is lost. The write that resumes then answers `OutputLost`. The event is sticky, so a loss just before the park ends the wait as well. When the job is stopped the wait returns 1, and `write!` unwinds to the job's guard and never returns to Roc. `finish!` parks the same way until the ring is empty. `open!` and `close!` wait for nothing. `open!` checks the format, the cap and the route and posts the engine's start to the stream's queue, `close!` posts its stop, and both return at once. In Zig each is one call to a Swift function.

*Ownership.* A stream's engine is made, started and stopped on a serial queue of its own, never the main thread, so a busy page doesn't delay sound. The stream is a host resource of its own kind in the job's handle table, with a cap of 4 a job and 4 an app. It is closed when Roc drops it or the job ends, however the job ends, which matters because a crash unwinds with `_longjmp` past any Swift cleanup. Closing stops the engine before the ring is freed.

*Limits and failures.* Four streams an app. A rate outside the range is `InvalidFormat`. When the stream's device goes, the next write answers `OutputLost` and the stream is closed.

*Deadlines.* A stream plays for as long as its job runs, and a task's timeout is capped at 600 s today (`docs/architecture.adoc:1168`), which is shorter than a song. This issue needs a task that can run with no deadline, as a streaming task can in "Stream updates from a worker task to the page".

## Modelling

*Quint.* `models/pcm_stream.qnt` models one stream across its job, the render thread and the stream's queue. Its state is the frames written and the frames the render thread is known to have taken, which between them bound the ring's fill; the writer (idle, copying, parked); the stream (open, finishing, closed); the engine (stopped, running); the job (running, stopping, ended); the device (present, lost); and the count of open streams. The actions carry the host's names: `open`, `engineStarted`, `write`, `waitForRoom`, `resume`, `renderPosted`, `finish`, `drained`, `close`, `engineStopped`, `stopJob`, `jobEnded` and `deviceLost`. A wait has the steps `models/worker_pool.qnt` gives one: `waitForRoom` is the writer's `park`, `deviceLost` is the only `wake`, and `resume` is the writer running again, with the cause the wait returned (woken, stopped or the deadline). The invariants:

- samples play in the order they were written, each once, and the fill stays between empty and 125 ms;
- a render never waits: `renderPosted` is allowed in every state of a running engine, and a render of an empty ring takes nothing and plays silence;
- a parked writer resumes on a stop, on `deviceLost` or on its deadline, and one that resumes on its deadline looks for room again, so room ends a wait at the next look;
- a `deviceLost` before the park is not lost: the wait that follows ends at once;
- no samples are copied between `waitForRoom` and its `resume`;
- `finish` returns only when the ring is empty or the stream is lost;
- the engine is stopped exactly once, before the ring is freed, so no render reads a freed ring;
- never more than four streams are open, and the fifth `open` answers `TooManyStreams`.

Witness runs to keep: a stop while the writer is parked for room, the device lost just before the writer parks, the device lost during `finish`, a job that ends with samples queued, and a crash between `open` and the first `write`. `host/tests/PcmStreamModelTests.swift` replays the traces the model generates against the real ring and stream with a stand-in for the render callback, restates each witness as a case of the same name, and runs a seeded walk. "Run the host's unit tests under Thread Sanitizer and Address Sanitizer" runs the ring's two threads under the sanitizer.

A stream has a job on the executors, the render thread, its own queue and the main thread, so the model is also validated from real runs, each stream as one instance:

1. The executor running the job records `open`, `write`, `waitForRoom`, `resume`, `finish` and `drained`, inside the job's guarded call. A `waitForRoom` and its `resume` may come from two executors, and the sequence number orders them. `close` is recorded by the thread that closes the stream: the executor running the job when Roc drops the handle, and whichever thread discards the job's table otherwise. The stream's queue records `engineStarted`, `engineStopped`, `renderPosted` and `deviceLost`. The main thread records `stopJob` and `jobEnded`. The arguments are counts of frames, a `write` also carries the count of frames taken that the writer saw when it looked for room, and a `resume` carries its cause.
2. The render callback must never wait, so it never calls the recorder, with `lossless` or without. After each render it stores the frames it took and the frames of silence it played in a fixed ring of records that it alone writes, with one store and no lock. The stream's queue, which may wait, drains that ring on a timer and records one `renderPosted` an entry. A record's place in the sequence is when it was drained, so the model has no action at the moment of a render: the count a `write` carries may run ahead of what `renderPosted` has reported and never ahead of what was written. A full ring of records is a counted drop, which makes the capture partial, and the validator refuses it. `open` and `close` are the posted halves of `engineStarted` and `engineStopped`, and `deviceLost` is the posted half of the `resume` it causes. The runtime records the same wait as `park`, `wake` and `resume` in the worker pool's trace, which is a separate instance.
3. The rules take the ring's size in frames and the cap of four streams as constants, and the model defines `restore` and `matches`.
4. Captures come from the PCM specs of the audio fixture, `tests/apps/audio`, where the job runs on the real executors, the main thread is real and `(render MS)` calls the render block on the main thread. A threaded case in `host/tests/` runs a writer against a second thread that calls the render block every 10 ms, and its capture is validated too. The device's own render thread is covered by the release check by hand.

*roc-star.* `tests/star/audio/correctness.roc` gains targets: `PcmProps` with a rate outside 8,000 to 192,000 is refused as `InvalidFormat` before any hosted call; a stereo block of odd length is `IncompleteFrame`; a block's bytes, read back by the suite, equal its samples bit for bit; each error byte maps to one tag. `tests/star/audio/perf.roc` encodes blocks of 480 to 480,000 samples with `max_growth: Linear`.

## Tests

Under `(audio-clock manual)` a stream renders offline as the session does: `(render MS)` pulls the stream, waiting before each chunk until the job has filled the ring or finished, so the same steps render the same samples on every run, with no output device. The writer's look every two milliseconds takes real time, as a sleep does in a spec, and changes no sample. `(expect-tone HZ DBFS)` then reads the result (`docs/specs.adoc`, "Drawing surfaces and audio").

The specs cover a tone heard at the right pitch and level, a write that parks for room and then completes while `(expect-workers :waiting 1)` holds, a job cancelled while it is parked leaving silence, a fifth stream refused, and a stream whose simulated device is lost answering `OutputLost`. They are specs of the audio fixture, `tests/apps/audio`, which gains a tone screen: a frequency, a level, Start and Stop.

## Documentation

- `docs/ui.adoc`, "Audio" (reference): `open_pcm!`, `write_samples!` and `finish!`, the format and its defaults (48 kHz stereo), the 125 ms queue, the wait when it is full and that other jobs run during it, clipping, the limit of four streams, and each error. "Workers" (reference): the line that a job "cannot wait" (`:818`) names the calls that now do.
- `docs/media.adoc` gains "Generate sound in a worker job" (how-to): start a task, open a stream in it, write blocks and finish. Its code is the tone job of `tests/apps/audio`, which the gate runs, and it links to the reference.
- `docs/architecture-media.adoc`, "Audio" (explanation): the per-stream engine, the ring and its rules for the render thread. A Mermaid sequence diagram follows one block from the job's write to the render thread's read, and a render's record from the callback through the drain to the capture. `docs/architecture-services.adoc`, "Workers", "Hosted effects" (explanation): the four hosted functions, the two that park and why only a lost device sets their event, and `WrongContext` on the page.
- `docs/specs.adoc`, "Drawing surfaces and audio" (reference): how `(render MS)` pulls a stream.
- `docs/wire-numbers.adoc`, "Hosted function names" and "Handle kind numbers" (reference): the prefix of the four hosted functions and the stream's handle kind.
- `docs/releasing.adoc` (how-to): a check by hand that plays the fixture's tone to a real output with `ROC_HOST_OBSERVE=lossless,to=PATH` and validates the capture, since only a real device runs the render thread.
- Release notes: "A worker job can play generated sound: `Audio.open_pcm!` opens a stream and `write_samples!` queues samples."

## Examples

This issue ships with a fixture and no example. None of the nine apps generates its sound: Music plays files, and Stopwatch's chime is a packaged sound. A metronome would be the app for it, and the set of examples is closed, so the feature's screen is the tone screen of `tests/apps/audio`.

An author still has code to read. The fixture's tone job is short and commented, and the how-to in the manual quotes it: why the sound is made in a job, how large a block to write, and what to do when a write answers `OutputLost`.

## Open questions

- Should a stream feed the `audio.*` surface sources, so a synth can draw its own scope? The tap sits on the session's EQ node (`host/Audio.swift:527-541`), so not without work. Recommendation: a follow-up issue, once one stream plays.
- Should a stream pass through the session's EQ and `Volume`? Recommendation: no. The session's graph is rebuilt for each source's format (`host/Audio.swift:268-275`), and a stream that outlives a `Load` must not be torn down with it.

## References

- Windows precedent: `platform/Audio.roc` (`PcmProps`, `PcmStream`, `open_pcm!`), `host/src/effects/audio/pcm.rs`, `docs/architecture.adoc` ("Effects that wait", "Playback and system measurements") in roc-native-windows.
- https://developer.apple.com/documentation/avfaudio/avaudiosourcenode
- https://developer.apple.com/documentation/avfaudio/avaudiosourcenoderenderblock
