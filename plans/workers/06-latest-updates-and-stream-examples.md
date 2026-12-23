---
title: Keep the latest update of a stream, and show streams in the examples
area: workers
kind: feature
size: M
depends_on: []
needs_roc_signals_release: no
touches: [platform/Worker.roc, platform/WorkerRuntime.roc, platform/StreamHost.roc, glue/SwiftGlue.roc, host/zig/src/stream.zig, host/zig/include/zl.h, host/workers/StreamQueue.swift, host/workers/WorkerThread.swift, host/workers/WorkPool.swift, host/workers/WorkerWaits.swift, host/effects/WorkService.swift, models/stream_delivery.qnt, host/tests/StreamDeliveryModelTests.swift, host/tests/StreamTests.swift, tests/star/services/, tests/apps/streams/, bench/app/, examples/mandelbrot/, docs/services.adoc, docs/background.adoc, docs/architecture-services.adoc]
---

`Worker.stream` sends a job's updates to the page, all of them and in order
([Streaming tasks](../../docs/services.adoc#streaming-tasks),
[Streams](../../docs/architecture-services.adoc#streams)). Two parts are left, in this order.

1. Mandelbrot draws with streams. It needs nothing new.
2. `keep: Latest`, files in updates and `Streaming` wait for the first app that needs
   one of them. What follows is their design until then. An app shows better than a
   plan what they should be.

## Mandelbrot streams its bands

`examples/mandelbrot/` draws a coarse picture at once and sharpens it in passes, one
stream for each band. An update is one pass over a band, sent as runs of one colour. It
uses the stream as it is, which keeps all updates. A pan stops the streams and starts
new ones.

- `Worker.stream` leaves the fixture-only list in `scripts/src/Repo.roc`, because an
  example uses it.
- A spec bounds the turns, and keeps each one within about 10 ms. It pans and presses a
  key while bands arrive, and each gets its turn at once.
- The change says where the API was awkward in the app's code. That decides whether
  `Streaming` is worth adding.
- `docs/background.adoc` gets a how-to: what to put in an update, and where large data
  goes.

## Keep the latest, and files in updates

```roc
StreamProps(input, update, error) := {
	..,
	keep : [All, Latest] ?? All,
}
```

`keep: Latest` replaces the queued update with the new one, and the job never waits. An
update that the page is reading stays, and the last one sent always arrives.
It suits progress, where only the newest figure matters. `Latest` may drop updates
because a job makes them and not a person. What a person does is never dropped. The
manual says so where it describes `keep`.

An update may hold `File`s, up to 16 unread in a stream. A `File` is shared, so a
dropped update only closes it, on the job's thread. A handle that moves stays refused.

- The request's first byte, now always `0`, is `1` for `Latest`.
- `StreamQueue.offer` replaces what is queued under `Latest`. It closes the files of
  the update that it replaces, on the job's thread.
- `emit!` takes the update's handles as a second argument, and each update in a
  frame says how many it has.
- `models/stream_delivery.qnt` gets `keep`. Under `Latest` at most one update is
  queued, the job never waits, and the page sees numbers that only grow, the last
  one sent among them.
- `update-sent` less `update-given` is the number that `Latest` dropped. A spec with
  `(hold-worker-replies)` sends 1,000 updates and expects one given, and a stream of
  files expects no file left open.
- `bench/app` gets `stream-latest`: the release after 1,024, 4,096 and 16,384 updates
  is `constant`.

## How a stream stands

```roc
Streaming(update, error) : {
	latest : Try(update, [NoUpdate]),
	updates : U64,
	state : [Unasked, Open, Ended, NotStarted(error), Failed(error), Timeout, Refused, NotSent(NotSent), TooDeep, NanKeys, TooManyFiles, Lost(WorkFault)],
}

stream_resource : StreamTask(input, update, error), { input : Signal(ctx, input), view : Signal(_, Streaming(update, error)) -> Elem(_) } -> Elem(ctx)
stream_resource_when : StreamTask(input, update, error), { input : Signal(ctx, [Run(input), Skip]), view : Signal(_, Streaming(update, error)) -> Elem(_) } -> Elem(ctx)
```

`latest` is the newest update and `updates` counts those delivered. The record never
keeps all updates. In `tests/star/services/correctness.roc` a `Model.Machine` checks
that no event leaves a final state and that the newest update stays after the end.
`perf.roc` folds frames into the record, `max_growth: Linear`.

Add the record only if apps would otherwise write it by hand.

## Note for roc-native-windows

Its streams differ in three ways, and the choices here would help there too.

- It gives each update a turn. A program that prints 10,000 lines then costs 10,000
  turns. Here all that is ready is one turn.
- It delivers as fast as the main thread can take. Under `Latest`, a quick producer
  then costs a turn for each update, and most of them are never drawn. Here a stream
  has at most one turn in a frame.
- It takes updates of 4 MiB, which the page decodes in a turn, and no files in them.
  Here an update has at most 64 KiB, and a large one travels as a `File`.

## Performance

- **What can grow:** updates a second, bytes an update, files in updates, updates in a
  stream's life, and open streams.
- **Record:** Mandelbrot's drawing spec, the specs of `tests/apps/streams`, and
  `stream-latest` in `bench/app`.
- **Expected cost:** under `Latest` the page decodes one update a frame, and the
  dropped ones never reach it. The `Streaming` record, the queue and the wait of a
  click don't grow with the updates sent so far.
- **Look for:** a turn that leaves the view unchanged, a turn that mostly decodes, and
  a job that encodes far more than is shown.
- **Queries:** `growth`, `turns`, `effects`, `workers`, `allocations` and `transitions`.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `keep: Latest`, files in updates, `Streaming` and both resources work as above.
- [ ] However fast a job sends under `Latest`, the page has one update a frame and the
  job never waits. A dropped update's files are closed.
- [ ] The model, its replay, the roc-star suites and the bench pass.
- [ ] Mandelbrot streams. Its spec bounds the turns, and input gets its turn between bands.
- [ ] The first app that needs `Latest`, files in updates or `Streaming` uses it.
- [ ] Its captures show that it is efficient, as "Performance" asks.
