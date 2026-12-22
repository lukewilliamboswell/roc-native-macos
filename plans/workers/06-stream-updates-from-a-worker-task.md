---
title: Stream updates from a worker task to the page
area: workers
kind: feature
size: L
depends_on: ["Take roc-signals engine 0.10.0 and own the platform's services", "Let a worker job wait without holding a pool slot", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites"]
needs_roc_signals_release: no
touches: [platform/Worker.roc, platform/WorkerRuntime.roc, platform/StreamHost.roc, platform/main.roc, glue/SwiftGlue.roc, host/zig/src/stream.zig, host/zig/include/zl.h, host/bridging.h, host/workers/WorkPool.swift, host/workers/WorkerThread.swift, host/workers/HostedStreams.swift (new), host/workers/ZlEvent.swift (new), host/core/StreamPacer.swift (new), host/effects/Effects.swift, host/effects/WorkService.swift, host/core/Requests.swift, host/roc_swift_abi.h, host/RocGlueCore.swift, host/RocGlueWorkers.swift, models/stream_delivery.qnt, host/tests/StreamDeliveryModelTests.swift, bench/app/, host/observe/, observatory/queries/, tests/star/services/, tests/star/host/StreamHost.roc, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/workers/, examples/checksum/, examples/mandelbrot/, docs/services.adoc, docs/background.adoc, docs/captures.adoc, docs/specs.adoc, docs/architecture-services.adoc, docs/wire-numbers.adoc]
---

Once this lands a task can send the page a sequence of updates while it
runs: progress through a long computation, lines from a program, readings
from a socket. Today a job answers once, and the manual says "the window
sees nothing of it until it answers" (`docs/services.adoc`). The worker's
reply is one `JobOutcome` (`host/workers/WorkerThread.swift`) delivered as
result tag `10` (`host/workers/WorkPool.swift`).

A stream must not become a way to put slow work on the main thread. So the
page takes updates no faster than it can show them, each update is small, and
large data stays in the worker or travels as a `File`.

Streaming needs frames that are not final (`terminal = 0` in the 12-byte
answer envelope of wire protocol 26, `EngineHost.with_updates` and
`Outcome.Update(Frame)` from engine 0.10.0), which the engine already has.

## Proposed API

The names and the shape are roc-native-windows' (`platform/Worker.roc`), and
the sequence is Roc's own `Stream`. The two resource functions take a record,
as the Roc Style Guide asks for three arguments or more.

```roc
StreamProps(input, update, error) := {
	name : Str,
	run! : input => Try(Stream(Try(update, error)), error),
	keep : [All, Latest] ?? All,
	timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
	memory_limit : [Unlimited, Mib(U32)] ?? Unlimited,
}

stream : StreamProps(input, update, error) -> StreamTask(input, update, error)

## What one turn of the page is given: the updates that have arrived since
## the last one, oldest first and never empty, or the end of a stream that ran out.
Frame(update) : [Updates(List(update)), Ended]

## Every frame reaches the site's reaction, one turn each.
ask : StreamTask(input, update, error), input -> Engine.Ask(Frame(update), StreamError(error))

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

`keep: All` delivers every update in order. The job waits in its next update
while 256 updates, 64 KiB or 16 files are unread. An empty update still
counts as one. `keep: Latest` keeps only the newest unread update and the job
never waits. `Streaming` shows how a stream stands: `latest` is the newest
update and `updates` counts those delivered. An app that needs every update,
such as one that lists the lines of a program, asks with `ask` and adds each
frame's list to its state in one step.

A stream has no timeout unless its props give one. Disposing the site stops
the job, and a new input stops the old stream and starts one for the new
value. `NotGranted` is the answer when `Grants.workers` is absent.

**How large an update may be.** One update encodes to at most 64 KiB. A
larger one ends the stream with `Lost(Contract)` and a sentence that says
what to do: keep the data in the worker and send what the page shows, or
write it to a file and send the `File`. An update may hold `File`s. They
cross as handles and cost nothing to send.

**What differs from Windows, and why.**

- Windows gives each update a turn of its own. A program that prints 10,000
  lines then costs 10,000 turns, and pacing those turns would make its
  output crawl. Here all that is waiting is one turn.
- Windows delivers as fast as the main thread can take it. Under `Latest` a
  quick producer then costs a turn for every update, most of them never
  drawn.
- Windows accepts updates of 4 MiB, which the page decodes in a turn, and no
  handles in them, so a stream of pictures has no other way.

The same three changes would help there.

## Host work

On the wire: `SERVICE_FX` kind `184`, whose payload is a `keep` byte (`0` =
`All`, `1` = `Latest`) and then a worker request. A delivery is a non-final
frame (`terminal = 0`, tag `192`) that holds a count, then each update's
length, bytes and number of files, with the files' handles in order. The
stream's end is the job's ordinary final answer (`terminal = 1`, tag `10`,
`11`, `7`, or `12`).

`StreamHost.emit! : List(U8), List(Handle) => U8` (`roc_stream_emit`) is
excluded from `RocHostedFunctions` in `glue/SwiftGlue.roc` and written in
Zig. It answers `0` when the update is queued, `144` in a job that is no
stream, `145` for an update over the limit, and `254` (`WrongContext`)
outside a task.

**The queue.** Each stream has a `StreamQueue`
(`host/workers/HostedStreams.swift`), shared by the job and `@MainActor`: the
unread updates, their bytes and files, and the flags `waiting` and `closed`,
in a `Mutex`. The mutex is held for one append or one take, never across a
wait or a call into Roc. An update that `Latest` replaces closes its files at
once. The type has no AppKit and no clock, so the model test drives it as it is.

**In the job** (`host/zig/src/stream.zig`). `roc_stream_emit` calls
`zl_host_stream_offer`, a Swift function declared in
`host/zig/include/zl.h` that returns before any wait. It takes the update's
files out of the job's table, appends or replaces the update, asks for a
delivery if the queue was empty, and says whether the job must wait. Then
`stream.zig` waits at the stream's event with no Swift frame on the stack. If
the job was stopped, it unwinds to its guard.

**The event's owner.** A callback on another thread may set an event while its
resource closes. One Swift class owns an event for every effect that waits,
in `host/workers/ZlEvent.swift`:

```swift
// `raw` never changes, and `zl_event_set` and `zl_event_free` are safe from
// any thread and never wait.
final class ZlEvent: @unchecked Sendable {
    let raw: OpaquePointer
    init() { raw = zl_event_new() }
    deinit { zl_event_free(raw) }
}
```

The resource and every callback in flight retain it, and nothing calls
`zl_event_free` by hand. `Cmd`, `Pty` and `Tcp` use it later.

**Delivery, at the pace of the page.** One `StreamPacer` on `@MainActor`
serves all streams. An offer to an empty queue asks it for a pass, through
`MainActorHop.post`.

- A pass starts at once when none has run within a frame (16 ms). Otherwise
  it starts one frame after the end of the last pass and its layout. So a
  first update is not delayed, and input always runs between two passes,
  however long one took.
- A pass takes everything that waits in each stream, up to 256 KiB over all
  of them, and begins after the stream that the last pass ended with. Each
  stream gets one frame, which is one engine turn, and the pass does one
  layout at its end.
- After a take the pass sets the event of a job that waits.
- There is one timer, armed only while an update is unread. A hidden window
  changes nothing: streams go on at the same pace, because the app may act on
  them.

The job's final answer waits behind its unread updates, so it is always the
last frame.

**Stopping.** `CANCEL` cancels the entry in `Requests`, closes the queue,
drops the unread updates with their files, and stops the job through
`WorkPool.cancel`, which also unwinds one that waits in `emit!`. A stopped
stream's worker instance is discarded and never reused.

**Limits.** Each open stream holds one place of the engine's `max_inflight`
(`32` by default) until it ends. It counts as runnable only while it
computes, and a waiting one is one of the 10,000 waiting jobs.

**What the recordings gain.** `samples` gets `handles_live`, the host handles
that are open in all tables, because a dropped update must close its files
and nothing shows that today. `worker_jobs` gets the updates a job sent and
the updates the page was given, so `workers` shows how many `Latest` skipped.
A delivery appears in `effects` and its turn in `turns`, as an answer does.

## Modelling

Quint, validated from captures. `models/stream_delivery.qnt` follows
`roc-native-windows/models/stream_delivery.qnt`. Its state: `keep`, the
queued updates and the producer's place (`Running`, `Waiting`), `closed`, the
job's phase, whether the end is pending, whether a pass is due, the turns
handed to the page and what the page has seen. Its actions are the methods of
`StreamQueue` and `StreamPacer`: `emit`, `wait`, `resume`, `finish`, `due`,
`take` (all that waits), `runTurn`, `close`.

Invariants: `invBounded` (never more than the limit unread), `invInOrder`,
`invNoneLost` (under `All`), `invEndLast` (the end is the last turn),
`invNoLostWake`, `invOneWakePerWait`, `invNothingAfterClose`, and two new
ones:

- `invOneTurnPerPass`: a pass gives a stream at most one turn;
- `invPassFollowsFrame`: no pass begins before the last one is over and a
  frame has passed;
- and, as a witness that this loses nothing, `quietStreamDeliversAtOnceTest`.

Other witness runs: `pacedUpdatesThenEndTest`,
`slowPageMakesProducerWaitTest`, `takeBeforeWaitIsNoLostWakeTest`,
`disposeStopsWaitingJobTest`, `latestNeverWaitsTest`,
`manyUpdatesOneTurnTest`.

On Windows the producer waits on a latch that another thread fires once. Here
it waits at the runtime's event, which stays set when it is set before the
wait, so the model keeps Windows' `fired` flag as "the event is set".

What the host records, through `Observe.transition("stream_delivery", ...)`:
`emit`, `wait`, `resume` and `finish` on the executor running the job, and
`due`, `take`, `runTurn` and `close` on `@MainActor`. The wake is the crossing
that is split: `take` posts it and `resume` is its delivery. Captures come
from the `ticks` specs of `tests/apps/workers` and Checksum's hashing spec.

`models/service_requests.qnt` already checks that a request gets no frame
after its final one and none after a cancel. This model takes that as given.

Host test. `host/tests/StreamDeliveryModelTests.swift` drives the real queue
and pacer with a clock it holds: it replays traces the model generates,
restates the witness runs as cases, and runs a seeded random walk with every
invariant checked after each step.

roc-star. In `tests/star/services/correctness.roc`:

- a `Model.Machine` over the `Streaming` record with events `Updates`,
  `Ended`, `Failed` and a platform reason: `updates` equals the updates seen,
  `latest` is the newest, the newest stays after the stream ends or fails,
  and no event moves the state out of a final one;
- for generated task names, inputs and keep rules, the request is read back
  by the test's mirror of the host's parser to the same values;
- for generated lists of updates with any files, a frame built by that mirror
  decodes to the same list.

`tests/star/services/perf.roc` gains, each `max_growth: Linear`: decoding a
frame of 1 to 256 updates, and folding `n` frames into a `Streaming` record,
which fails if the record ever keeps every update.
`tests/star/host/StreamHost.roc` is the stand-in hosted module.

## Tests

Specs in `tests/apps/workers`, on a `ticks` stream:

- three ticks arrive in order and the state ends `Ended`; `(await-work)`
  now also waits for open streams to end;
- `keep: All` with the page held behind: a setup form `(hold-updates)` stops
  delivery until a step `(release-updates)`. The spec expects
  `(expect-workers :waiting 1)` once the queue is full, releases, and sees
  every update, with one turn for the queue that was full;
- `keep: Latest` under the same hold sends 1,000 updates and shows the
  newest, with `(expect-work (roc-turn 1))`;
- a stream of files under `Latest`: the skipped ones leave no temporary file;
- disposing the site stops the job: `:stopped 1`;
- `run!` answering `Err` shows `NotStarted`, and an item `Err` shows
  `Failed` after the updates before it;
- an update over 64 KiB shows `Lost(Contract)`.

**The bench.** A scenario `stream` in `bench/app` holds the page, sends 256,
1,024 and 4,096 updates and releases it. Under `Latest` the release is
`constant`. Under `All` it is `linear` in the updates and takes one turn for
each full queue. A second spec opens 2, 8 and 32 streams that each wait with
one update. What the page has already seen must not cost anything, so its
last step sends one more update and is `constant`.

**Below AppKit.** The model test above and a threaded test, in which a job
emits while the main thread takes and cancels, need sanitizers and exact
interleavings. They stay host tests. There is no bench beside `bench/app`.

## Documentation

- `docs/services.adoc`, "Workers" (reference): a new section "Streaming
  tasks" with `StreamProps`, `ask` and `Frame`, the two resources, the keep
  rules, the limits, the pace, and each `state`.
- `docs/background.adoc` (how-to): what to put in an update, and where large
  data goes.
- `docs/specs.adoc`, "Setup" and "Steps" (reference): `(hold-updates)` and
  `(release-updates)`.
- `docs/captures.adoc` (reference): the new columns.
- `docs/architecture-services.adoc`, "Workers" (explanation): a new section
  "Streams": the queue, the pacer, the job's part and `@MainActor`'s part,
  and the limits, with a Mermaid sequence diagram of one update.
- `docs/wire-numbers.adoc` (reference): service kind `184`, answer tag
  `192`, `roc_stream_` prefix, and `emit!`'s answers (`144`, `145`, `254`).
- Release notes: "`Worker.stream` sends updates to the page while a task
  runs."

## Examples

Two apps each show one keep rule.

Checksum (`examples/checksum/`) hashes files of several gigabytes. With a
streaming task its progress bar moves while the digest is computed, the
window shows bytes done and the rate, and Stop ends the job. That is
`keep: Latest`: only the newest progress figure matters.

Mandelbrot (`examples/mandelbrot/`) draws a coarse picture at once and
sharpens it in passes, one streaming job per band. That is `keep: All`
with a short stream: each pass is drawn, and a pan disposes the streams
and starts new ones. An update is one pass over a band, sent as runs of one
colour. The spec bounds its bytes well under the limit.

Each app's stream carries a comment that says which keep rule it uses and
why. The `ticks` stream and the held-page specs stay in
`tests/apps/workers/`.

## Decisions

- **A frame carries a list.** The other way to pace `All` is a few updates a
  frame, each with its own turn. That limits a program's output to a few
  hundred lines a second and still costs a turn for each line.
- **The pace is a fixed frame, not the display's own signal.** A display link
  stops with a hidden window, and then a stream under `All` would stop its job.
- **`File` in an update, and no other handle.** A `File` is shared, so a
  dropped update only closes it. Handles that move wait for `workers/11`.
- **A limit of 64 KiB an update.** It holds a page of rows or the runs of a
  band. A limit that authors meet in development is better than a slow turn
  that users meet later.

## Performance

- **What can grow:** Updates a second, bytes an update (up to 64 KiB), updates in a stream's life and open streams. The `Streaming` record, the queue and the wait of a click must not grow with the updates already sent.
- **Record:** The `ticks` specs of `tests/apps/workers`, Checksum's hashing spec, Mandelbrot's drawing spec, the roc-star suite `tests/star/services/perf.roc`, and the scenario `stream` in `bench/app`.
- **Expected cost:** For each frame shown, at most one turn a stream and one layout in all, however many updates were sent. Under `Latest` the page decodes one update and the skipped ones never reach it. An update is copied out of the job's heap once and into the page's list once. A waiting producer uses no CPU and wakes once for each time it waited. Nothing runs while no update is unread. `(expect-work (roc-turn …))` bounds the turns.
- **Look for:** A turn for an update that leaves the view unchanged. A turn whose `turn_ms` is mostly decoding: send less, or a `File`. Encoding under `Latest` in a job that sends far more than is shown. The pacer's timer armed with nothing to deliver.
- **Queries:** `growth`, `turns`, `syncs`, `effects`, `workers` (updates sent and delivered), `allocations`, `resources` (`handles_live`, `idle_wakeups`) and `transitions` (`emit`, `wait`, `due`, `take`, `runTurn`).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Worker.stream`, `ask`, `Frame`, `StreamProps`, `Streaming`, `stream_resource` and `stream_resource_when` work as above, and a stream is a builtin `Stream` that the platform's own code pulls.
- [ ] However fast a job sends, the page takes at most one turn a stream and one layout for each frame shown, and never more than 256 KiB. The pacer's host test and the `Latest` spec show it by count.
- [ ] Under `All` every update arrives in order before the final answer. A job that is ahead waits without a thread, and `CANCEL` or a disposed site unwinds it.
- [ ] An update over 64 KiB is `Lost(Contract)` with a sentence that says where large data goes. Files in a delivered update reach the page, and those in a skipped or dropped one are closed.
- [ ] `models/stream_delivery.qnt` and its witnesses pass, `host/tests/StreamDeliveryModelTests.swift` passes in plain, ASan and TSan builds, and captures of `tests/apps/workers` and `examples/checksum` validate.
- [ ] `samples` has `handles_live`, `worker_jobs` has the updates sent and delivered, and the `stream` scenario of `bench/app` passes.
- [ ] `WorkerThread.o` passes `Build.park_check`, the roc-star suites pass with `max_growth: Linear`, and `blueprint run check` and `blueprint run docs` pass.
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
