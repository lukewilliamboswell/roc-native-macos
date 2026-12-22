---
title: Stream updates from a worker task to the page
area: workers
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Let a worker job wait without holding a pool slot", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Worker.roc, platform/WorkerRuntime.roc, platform/StreamHost.roc, platform/main.roc, glue/SwiftGlue.roc, host/zig/src/stream.zig, host/zig/include/zl.h, host/bridging.h, host/workers/WorkPool.swift, host/workers/WorkerThread.swift, host/workers/HostedStreams.swift (new), host/effects/Effects.swift, host/effects/WorkService.swift, host/core/Requests.swift, host/roc_swift_abi.h, host/RocGlueCore.swift, host/RocGlueWorkers.swift, models/stream_delivery.qnt, host/tests/StreamDeliveryModelTests.swift, bench/workers/, tests/star/services/, tests/star/host/StreamHost.roc, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/workers/, examples/checksum/, examples/mandelbrot/, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc]
---

Once this lands a task can send the page a sequence of updates while it
runs: progress through a long computation, lines from a program, readings
from a socket. Today a job answers once, and the manual says "the window
sees nothing of it until it answers" (`docs/services.adoc`); the worker's
reply is one `JobOutcome` (`host/workers/WorkerThread.swift`) delivered as
result tag `10` (`host/workers/WorkPool.swift`).

Streaming needs frames that are not final (`terminal = 0` in the 12-byte
answer envelope of wire protocol 26, `EngineHost.with_updates` and
`Outcome.Update(Frame)` from engine 0.10.0), so this builds directly on
"Take roc-signals engine 0.10.0 and own the platform's services".

## Proposed API

Ported from roc-native-windows `platform/Worker.roc`, updated to take a
record for 3+ arguments per the Roc Style Guide and including
`memory_limit` (`workers/13`) and `NotGranted` (`security/01`):

```roc
StreamProps(input, update, error) := {
	name : Str,
	run! : input => Try(Stream(Try(update, error)), error),
	keep : [All, Latest] ?? All,
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	memory_limit : [Unlimited, Mib(U32)] ?? Unlimited,
}

stream : StreamProps(input, update, error) -> StreamTask(input, update, error)

Streaming(update, error) : {
	latest : Try(update, [NoUpdate]),
	updates : U64,
	state : [
		Unasked,
		Open,
		Ended,
		NotGranted,
		NotStarted(error),
		Failed(error),
		Timeout,
		Refused,
		TooDeep,
		NanKeys,
		TooManyFiles,
		Lost(WorkFault),
	],
}

stream_resource : StreamTask(input, update, error), { input : Signal(ctx, input), view : Signal(_, Streaming(update, error)) -> Elem(_) } -> Elem(ctx)
stream_resource_when : StreamTask(input, update, error), { input : Signal(ctx, [Run(input), Skip]), view : Signal(_, Streaming(update, error)) -> Elem(_) } -> Elem(ctx)
```

```roc
ticks : Worker.StreamTask(U64, U64, [WrongContext])
ticks = Worker.stream({
	name: "example.org/clock/ticks",
	run!: |wanted| Ok(
		Stream.custom(0.U64, Ok(wanted), |n|
			if (n >= wanted) Err(NoMore) else Ok((System.sleep!(100).map_ok(|_| n + 1), n + 1))),
	),
})

Worker.stream_resource(ticks, {
	input: count,
	view: |s| Ui.text(s.map(|v| "${v.updates.to_str()} ticks")),
})
```

`keep: All` delivers every update in order, and the job waits when the page
is 8 updates or 4 MiB behind (an empty 0-byte update still counts as 1
update toward the 8-update bound). `keep: Latest` holds only the newest
unread update in the queue and the job never waits; `Streaming.updates`
counts updates delivered to the page. A stream has no timeout unless its
props give one. Disposing the site stops the job, and a new input stops the
old stream and starts one for the new value. `memory_limit` defaults to
`Unlimited`, and `NotGranted` is returned when `Grants.workers` is absent.

`StreamHost.emit! : List(U8) => List(U8)` is excluded from
`RocHostedFunctions` in `glue/SwiftGlue.roc` and implemented in Zig.

## Host work

On the wire this matches Windows: `SERVICE_FX` kind `184`, whose payload
is a `keep` byte (`0` = `All`, `1` = `Latest`) and then a worker request;
each update is a non-final frame (`terminal = 0`, tag `192`, `nhandles = 0`,
and the update's bytes); the stream's end is the job's ordinary final
answer (`terminal = 1`, tag `10`, `11`, `7`, or `12`). `StreamHost.emit!`
(`roc_stream_emit`) answers an empty list when queued, byte `144` when
called from a non-streaming job, `145` + `u64` bound (`4_194_304`) for an
update over 4 MiB (`Lost(Contract)`), and `254` (`WrongContext`) outside
a task.

`@MainActor` (`host/effects/Effects.swift`, `host/effects/WorkService.swift`,
`host/workers/WorkPool.swift`). `ServiceTable` routes kind `184` (under
`Authority.grant(.workers, denied: .stop)`) to `WorkService.startStream`,
which registers the flight in `Requests` (`host/core/Requests.swift`) and
starts a `WorkJob` marked as a stream with its `keep` rule. Each stream
has a `StreamQueue` object (`host/workers/HostedStreams.swift`), shared by
the job and `@MainActor`, synchronizing its state (the unread updates,
their byte total, `waiting` flag, and `closed` flag) with
`Synchronization.Mutex<State>` rather than a raw inline `os_unfair_lock`
(avoiding Swift value-type copy and exclusivity undefined behaviour). The
mutex is held only for one enqueue or dequeue and is never held across a
wait or a call into Roc (`Build.park_check` verifies `WorkerThread.o`
remains free of `_os_unfair_lock_lock` and mutex acquisition symbols).

In the job (`host/zig/src/stream.zig`). `roc_stream_emit` parks on
backpressure, so it lives in Zig and `Build.parking` gains `_zl_event_wait`.
It calls `zl_host_stream_offer` in `host/workers/HostedStreams.swift`
(declared in `host/zig/include/zl.h` and checked by `Build.defined_for_zig`),
which checks size `<= 4_194_304`, locks `StreamQueue`'s
`Synchronization.Mutex<State>`, appends or replaces the unread update,
records whether the queue was empty (`shouldSchedule`) and whether `All`
is full (`>= 8` updates or `>= 4_194_304` bytes, `shouldPark`), and
releases the mutex before returning. When `shouldSchedule` is true,
`zl_host_stream_offer` hops to `@MainActor` via `MainActorHop.post`
(`host/core/MainActorHop.swift`, honoring `Build`'s `Task {` placement
rule from `host-refactor/11`) to drain the queue.
When `shouldPark` is true, `stream.zig` calls `zl_event_wait(event, UINT64_MAX)`
with no Swift frame on the stack; on return `1` (stopped) it `_longjmp`s
to the job guard.

Delivery. The `@MainActor` drain task checks `Requests` generation ID and
`StreamQueue.closed`, takes one update, delivers it to the engine via
`Host.answer(..., last: false, as: 192)`, sets the stream's `zl_event_set`
if the producer was waiting, and schedules another `@MainActor` hop while
updates remain. One update is one engine turn, so a burst never starves
clicks or timers. The job's final answer goes through the same queue (or
drains behind pending updates in `StreamQueue`) so the final frame always
arrives after the last update.

Stopping. `CANCEL` from the engine cancels the entry in `Requests`, sets
`StreamQueue.closed`, discards unread updates, clears any waiting
`zl_event_set`, and stops the worker via `WorkPool.cancel`, which also
unwinds a job parked in `emit!`. A stopped stream's worker instance is
discarded and never reused.

Limits. Each open stream holds one slot of the engine's `max_inflight`
bound (`32` by default) until it ends, and counts as runnable only while
computing. A parked stream counts against the `10_000` waiting jobs.

Catalog: none beyond "Let a worker job wait without holding a pool slot".

## Modelling

Quint, validated from captures. `models/stream_delivery.qnt` follows
`roc-native-windows/models/stream_delivery.qnt` with one change. Its state: `keep`, the queued updates, the held update and
the producer's place (`Running`, `Waiting`), `closed`, the job's phase,
whether the end is pending, the turns handed to the page and what the page
has seen. Its actions are `StreamQueue`'s methods: `emit`, `wait` (Windows'
`arm`), `resume`, `finish`, `take`, `runTurn`, `close`.

Invariants, all kept: `invBounded` (never more than the limit unread),
`invInOrder`, `invNoneLost` (under `All`), `invEndLast` (the end is the
last turn), `invNoLostWake`, `invOneWakePerWait`,
`invHeldOnlyWhileWaiting`, `invNothingAfterClose`.

Witness runs, all kept: `pacedUpdatesThenEndTest`,
`slowPageMakesProducerWaitTest`, `takeBeforeArmIsNoLostWakeTest` (here
`takeBeforeWaitIsNoLostWakeTest`), `disposeStopsWaitingJobTest`,
`latestNeverWaitsTest`.

On Windows the producer waits on a latch that another thread fires once.
Here it waits at the runtime's event, which stays set when it is set
before the wait, so the model keeps Windows' `fired` flag as "the event is
set".

What the host records, through `Observe.transition("stream_delivery", ...)`:
`emit`, `wait`, `resume` and `finish` on the executor running the job, and
`take`, `runTurn` and `close` on `@MainActor`. The wake is the crossing
that is split: `take` posts it on `@MainActor` and `resume` is its
delivery on an executor. The producer never waits for the main thread
except in the model's own `wait`. `Observe.snapshot` writes `KEEP` and
`LIMIT` first for `restore` and `matches`, and `scripts/src/Trace.roc`
validates captures in 200-step `.then()` windows (`ROC_HOST_OBSERVE=lossless`).
Captures come from the `ticks` specs of `tests/apps/workers/`, Checksum's
hashing spec (`examples/checksum/`), and the `stream` bench with ten
streams.

`models/service_requests.qnt`, from the engine upgrade, already checks
that a request gets no frame after its final one and none after a cancel.
This model takes that as given and checks the queue between the worker
and the request.

Host test. `host/tests/StreamDeliveryModelTests.swift` drives the real
`StreamQueue` from two threads' worth of calls on one thread: it replays
traces the model generates, restates the witness runs as cases, and runs a
seeded random walk with the eight invariants checked
after each step (roc-native-windows `host-scheduler/src/stream_model.rs`).

roc-star. New targets in `tests/star/services/correctness.roc`, the suite
the engine upgrade starts:

- a `Model.Machine` over the `Streaming` record with events `Update`,
  `Ended`, `Failed` and a platform reason, checked with `Model.check`:
  `updates` equals the updates seen, `latest` is the newest, the newest
  stays after the stream ends or fails, and no event moves the state out of
  a final one;
- for generated task names, inputs and keep rules, the request
  `WorkerRuntime.stream_request` frames is read back by the test's mirror
  of the host's parser to the same values;
- `stream_outcome` maps every frame the host can send to one of `Update`
  or `End`.

`tests/star/services/perf.roc` gains: sending and receiving one update of `n`
bytes, `n` from 1 KiB to 4 MiB, `max_growth: Linear`; and folding `n`
updates into a `Streaming` record, `max_growth: Linear`, which fails if the
record ever keeps every update. `tests/star/host/StreamHost.roc` is the
stand-in hosted module.

## Tests

Specs in `tests/apps/workers`, on a `ticks` stream:

- three ticks arrive in order and the state ends `Ended`; `(await-work)`
  now also waits for open streams to end;
- `keep: All` with a page held behind: a setup form `(hold-updates)` stops
  delivery until a step `(release-updates N)`; the spec expects
  `(expect-workers :waiting 1)` after the ninth update, releases, and sees
  all of them;
- `keep: Latest` under the same hold shows only the newest;
- disposing the site stops the job: `:stopped 1`;
- `run!` answering `Err` shows `NotStarted`, and an item `Err` shows
  `Failed` after the updates before it;
- an update over 4 MiB is a contract fault: `Lost(Contract)`.

The `stream` scenario joins `bench/workers/`: producers that emit through
a queue the consumer drains slowly. In the gate, by count: under `All`
every update is delivered in order and none is lost. Reported: updates a
second and the time a producer spends parked.

## Documentation

- `docs/services.adoc`, "Workers" (reference): a new section "Streaming
  tasks" with `StreamProps`, `stream_resource`, `stream_resource_when`,
  the two keep rules, the 8-update and 4 MiB limits, the default of no
  timeout, what disposing the site does, and each `state`.
- `docs/specs.adoc`, "Setup" and "Steps" (reference): `(hold-updates)` and
  `(release-updates N)`.
- `docs/architecture-services.adoc`, "Workers" (explanation): a new section
  "Streams": `StreamQueue`, `host/zig/src/stream.zig`, the job's part and
  `@MainActor`'s part in it, and the limits, with a Mermaid sequence
  diagram of one update.
- `docs/wire-numbers.adoc` (reference): service kind `184`, answer tag
  `192`, `roc_stream_` prefix, and `emit!` error codes (`144`, `145`, `254`).
- Release notes: "`Worker.stream` sends updates to the page while a task
  runs."

## Examples

Two of the nine apps each show one keep rule.

Checksum (`examples/checksum/`) hashes files of several gigabytes. With a
streaming task its progress bar moves while the digest is computed, the
window shows bytes done and the rate, and Stop ends the job. That is
`keep: Latest`: only the newest progress figure matters.

Mandelbrot (`examples/mandelbrot/`) draws a coarse picture at once and
sharpens it in passes, one streaming job per band. That is `keep: All`
with a short stream: each pass is drawn, and a pan disposes the streams
and starts new ones.

Each app's stream carries a comment that says which keep rule it uses and
why. The `ticks` stream and the held-page specs stay in
`tests/apps/workers/`.

## Decisions

- **Disallow handles inside stream updates**: Stream updates carry pure
  bytes only, matching Windows. A task that produces files or moving
  handles returns them in its final answer.
- **Synchronize `StreamQueue` with `Synchronization.Mutex<State>`**: Guard
  stream buffer and state transitions with `Synchronization.Mutex<State>`
  rather than a raw inline `os_unfair_lock`, avoiding Swift value-type
  copy and exclusivity undefined behaviour.

## Performance

- **What can grow:** Updates a second, bytes an update (up to 4 MiB), updates in a stream's life and open streams. The `Streaming` record, the queue and the wait of a click must not grow with the updates already sent.
- **Record:** The `ticks` specs of `tests/apps/workers`, Checksum's hashing spec, the roc-star suite `tests/star/services/perf.roc`, and a scenario in `bench/app` with 100, 1,000 and 10,000 updates of 1 KiB, and 50 updates of 1 KiB, 32 KiB and 1 MiB.
- **Expected cost:** At most one turn and one hop to the main thread for each delivered update, and one layout for what it changed. Name each copy of an update from `emit!` to the decoded value and add no other. A parked producer uses no CPU and wakes once for each time it parked. `(expect-work (roc-turn …))` bounds the turns.
- **Look for:** Under `Latest`, a fast producer and a quick page giving a turn for every `emit!`, far more than the display shows. Updates that leave the view unchanged. A large update decoded on the main thread where the job could send a summary.
- **Queries:** `turns`, `syncs`, `effects`, `workers`, `allocations` and `transitions` (`emit`, `wait`, `take`, `runTurn`).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Worker.stream`, `StreamProps`, `Streaming`, `stream_resource`, and `stream_resource_when` (record-argument forms) are implemented in `platform/Worker.roc`, `platform/WorkerRuntime.roc`, and `platform/StreamHost.roc` (`roc_stream_emit` excluded from `RocHostedFunctions` in `glue/SwiftGlue.roc`, regenerating `host/roc_swift_abi.h`, `host/RocGlueCore.swift`, and `host/RocGlueWorkers.swift`).
- [ ] `host/zig/src/stream.zig` and `host/workers/HostedStreams.swift` (`StreamQueue` synchronized with `Synchronization.Mutex<State>`, off-thread wake hops routed through `MainActorHop.post`, `zl_host_stream_offer` verified by `Build.defined_for_zig`) enforce the 8-update / 4 MiB bounds, `4_194_304`-byte per-update cap (`145` -> `Lost(Contract)`), `WrongContext` (`254`), and non-stream refusal (`144`), and keep `WorkerThread.o` free of forbidden Rule 13 symbols under `Build.park_check`.
- [ ] `@MainActor` drains one update per turn via `Requests` generation checks, delivers `terminal = 0` tag-`192` frames in order before the final answer, and wakes/cancels parked producers cleanly on `CANCEL` or site disposal.
- [ ] `models/stream_delivery.qnt` (all 8 invariants, 5 witnesses, `restore`/`matches`) passes `quint test` and `quint run --mbt`, `host/tests/StreamDeliveryModelTests.swift` passes in plain/ASan/TSan builds, and `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/workers/`, `examples/checksum/`, and the `stream` bench.
- [ ] `tests/star/services/{correctness,perf}.roc` (`max_growth: Linear`), `tests/apps/workers/` (`(hold-updates)` / `(release-updates N)` specs), `bench/workers/run.sh --smoke`, `examples/{checksum,mandelbrot}/` streams, `docs/`, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- roc-native-windows `platform/Worker.roc` (`StreamProps` to
  `stream_resource_when`), `platform/WorkerRuntime.roc` (`stream_request`,
  `pump!`), `platform/StreamHost.roc`, `host/src/effects/streams.rs`,
  `host/crates/host-scheduler/src/stream.rs` and `stream_model.rs`;
  `models/stream_delivery.qnt`; `docs/apps.adoc`, "Stream updates from a
  worker task".
- roc-signals 0.10.0 `engine/Services.roc` (`Policy`, `Outcome`).
- roc-star `docs/modelling.adoc` (`Model.Machine`, `Model.check`) and
  `docs/performance.adoc` (`Bench.workload`, `max_growth`).
- Dispatch main queue:
  https://developer.apple.com/documentation/dispatch/dispatchqueue/main
