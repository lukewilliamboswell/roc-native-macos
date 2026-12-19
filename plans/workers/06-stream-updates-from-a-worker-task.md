---
title: Stream updates from a worker task to the page
area: workers
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Let a worker job wait without holding a pool slot", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Worker.roc, platform/WorkerRuntime.roc, platform/StreamHost.roc, platform/main.roc, host/zig/src/stream.zig, host/Workers.swift, host/Effects.swift, host/roc_swift_abi.h, host/RocGlue.swift, models/stream_delivery.qnt, host/tests/StreamDeliveryModelTests.swift, bench/workers, tests/star/services, tests/star/host/StreamHost.roc, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/workers, examples/checksum, examples/mandelbrot, docs/ui.adoc, docs/specs.adoc, docs/architecture-services.adoc]
---

Once this lands a task can send the page a sequence of updates while it
runs: progress through a long computation, lines from a program, readings
from a socket. Today a job answers once, and the manual says "the window
sees nothing of it until it answers" (`docs/ui.adoc:818`); the worker's
reply is one `JobOutcome` (`host/Workers.swift:406`) delivered as result
tag 10 (`host/Workers.swift:1051`).

Streaming needs frames that are not final. roc-signals has them from 0.10.0
(`engine/Services.roc`, `Outcome`'s `Update(Frame)`, and the `Subscription`
delivery policy), and this platform pins 0.8.0-rc2
(`platform/main.roc:26`), so this follows the upgrade. It needs no further
engine release.

## Proposed API

Ported from roc-native-windows `platform/Worker.roc` with the same names.
"Take roc-signals engine 0.10.0 and own the platform's services" ports
`Worker.roc` and `WorkerRuntime.roc` and leaves streaming tasks out; this
issue ports that part:

```roc
StreamProps(input, update, error) := {
	name : Str,
	run! : input => Try(Stream(Try(update, error)), error),
	keep : [All, Latest] ?? All,
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
}

stream : StreamProps(input, update, error) -> StreamTask(input, update, error)

Streaming(update, error) : {
	latest : Try(update, [NoUpdate]),
	updates : U64,
	state : [Unasked, Open, Ended, NotStarted(error), Failed(error), Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkFault)],
}

stream_resource : StreamTask(input, update, error), Signal(ctx, input), (Signal(_, Streaming(update, error)) -> Elem(_)) -> Elem(ctx)
stream_resource_when : StreamTask(input, update, error), Signal(ctx, [Run(input), Skip]), (Signal(_, Streaming(update, error)) -> Elem(_)) -> Elem(ctx)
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

Worker.stream_resource(ticks, count, |s| Ui.text(s.map(|v| "${v.updates.to_str()} ticks")))
```

`keep: All` delivers every update in order, and the job waits when the page
is eight updates or 4 MiB behind. `keep: Latest` holds only the newest
unread update and the job never waits. A stream has no timeout unless its
props give one. Disposing the site stops the job, and a new input stops the
old stream and starts one for the new value.

Two differences from Windows. `memory_expect` and `memory_limit` are left
out of `StreamProps`, since this host has no memory scheduler ("Stop a job
that outgrows its `memory_limit`" adds the second). `NotGranted` joins the
state when "Add Grants and refuse services an app did not declare" lands,
as it does for a task.

## Host work

On the wire this is Windows' design unchanged, so the ported Roc needs no
edits: service kind 184, whose payload is a keep byte and then a worker
request; each update is a non-final frame with tag 192 and the update's
bytes; the stream's end is the job's ordinary answer (tag 10, 11, 7 or 12).
One hosted function, `StreamHost.emit! : List(U8) => List(U8)`, bound as
`roc_stream_emit`. It answers an empty list when the update is queued, 144
when the job is not a stream's, 145 and the bound for an update over 4 MiB,
and 254 outside a task.

Main thread. `Effects.swift` routes kind 184 to `startStream`, which builds
a `WorkJob` as `startWork` does (`host/Workers.swift:871`) and marks it a
stream with its keep rule. Each stream has a queue object, `StreamQueue`,
shared by the job and the main thread under an `os_unfair_lock`: the
unread updates, their byte total, and a closed flag. The lock is held for
one append or one take and never across a wait.

In the job. `roc_stream_emit` can wait, so it is a Zig function of the
runtime ("Let a worker job wait without holding a pool slot"). It calls a
Swift function, `streamOffer`, which appends to the queue (or replaces the
one unread update under `Latest`), schedules one `DispatchQueue.main.async`
block if the queue was empty, and returns whether the producer must wait.
Under `All`, when the queue already holds eight updates or 4 MiB, the Zig
function then parks at the stream's event with `zl_event_wait`, so the job
holds no executor while the page catches up. No Swift frame is on the
stack at the park.

Delivery. The main-thread block takes one update, delivers it to the engine
as a non-final frame, sets the stream's event if the producer was waiting,
and schedules itself again while updates remain. One update is one engine
turn, so a burst never starves a click. The job's final answer goes through
the same queue behind the last update, which keeps the order.

Stopping. `CANCEL` of the request closes the queue, drops its unread
updates and stops the worker through `stopWorker`, which also wakes a job
waiting in `emit!`. A stream's worker is not reused after a stop, as for
any job.

Limits. Each open stream holds one slot of the engine's in-flight bound
(32 by default) until it ends, and counts as runnable only while it
computes. A stream that waits counts against the 10,000 waiting jobs.

Catalog: none beyond the waiting issue's.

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

What the host records, through `Observe.transition`: `emit`, `wait`,
`resume` and `finish` on the executor running the job, and `take`,
`runTurn` and `close` on the main thread. The wake is the crossing that
is split: `take` posts it on the main thread and `resume` is its
delivery on an executor. The producer never waits for the main thread
except in the model's own `wait`. The model takes `KEEP` and `LIMIT` as
constants and defines `restore` and `matches`. Captures come from the
`ticks` specs of `tests/apps/workers`, Checksum's hashing spec, and the
`stream` bench with ten streams.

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

- `docs/ui.adoc`, "Workers" (reference): a new section "Streaming tasks" with the two
  keep rules, the eight-update and 4 MiB limits, the default of no timeout,
  what disposing the site does, and each `state`.
- `docs/specs.adoc`, "Setup" and "Steps" (reference): `(hold-updates)` and
  `(release-updates N)`.
- `docs/architecture-services.adoc`, "Workers" (explanation): a new section
  "Streams": the queue, the job's part and the main thread's part in it,
  and the limits, with a Mermaid sequence diagram of one update. Service kind 184, answer tag 192 and the `emit!`
  codes join the wire numbers chapter.
- Release notes: "`Worker.stream` sends updates to the page while a task
  runs."

## Examples

Two of the nine apps each show one keep rule.

Checksum (`examples/checksum`) hashes files of several gigabytes. With a streaming task its
progress bar moves while the digest is computed, the window shows bytes
done and the rate, and Stop ends the job. That is `keep: Latest`: only the
newest progress figure matters.

Mandelbrot (`examples/mandelbrot`) draws a
coarse picture at once and sharpens it in passes, one streaming job per
band. That is `keep: All` with a short stream: each pass is drawn, and a
pan disposes the streams and starts new ones.

Each app's stream carries a comment that says which keep rule it uses and
why. The `ticks` stream and the held-page specs stay in
`tests/apps/workers`.

## Open questions

- Should an update carry a file? Windows refuses any handle in an update.
  Recommendation: the same, and a task that produces files answers them at
  its end.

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
