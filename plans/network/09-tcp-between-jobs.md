---
title: Keep a TCP connection open between jobs
area: network
kind: feature
size: S
depends_on: ["Open TCP and TLS connections from a worker job with `Tcp`", "Send a process or connection between the page and a job", Replay TCP connections from fixtures in specs, "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [platform/Tcp.roc, host/effects/Tcp.swift, host/core/TcpState.swift, host/workers/Workers.swift, host/tests/, models/tcp_connection.qnt, tests/star/tcp/, cli/Spec.roc, scripts/src/Spec.roc, tests/apps/tcp, docs/connections.adoc, docs/services.adoc, docs/specs.adoc, docs/architecture-services.adoc]
---

A job can answer with the `Connection` it opened, the page can keep it in a cell, and a later job can take it and carry on the conversation. An app then pays for one TCP and TLS handshake across many requests, and can keep a session (a logged-in mail connection, a database protocol) alive between a person's actions. After "Open TCP and TLS connections from a worker job with `Tcp`" a connection lives in one job, and the handles issue it builds on refuses a handle that moves in a job's answer with a contract fault.

## Proposed API

`Connection` gains the three derived/codec members a value needs to travel in a job's request and answer, matching `roc-native-windows/platform/Tcp.roc` (handle kind `24`):

```roc
Connection :: { handle : EngineHost.HostHandle }.{
	...
	## Structural equality: two values are equal when they name the same open connection.
	is_eq : _
	## How a `Connection` is written to and read from a job's request or
	## answer.
	encoder_for : encoding -> (Connection, state -> Try(state, err))
	parser_for : encoding -> (state -> Try({ value : Connection, rest : state }, err))
}
```

```roc
ask : Worker.Task({ connection : Tcp.Connection, path : Str }, { connection : Tcp.Connection, status : Str }, [Io(Tcp.IoError), Line(Tcp.LineError), NoStatus])
ask = Worker.task({
	name: "example.org/check/ask",
	run!: |{ connection, path }| {
		connection.write!(head_request(path)) ? |problem| Io(problem)
		status = status_line!(connection)?
		Ok({ connection, status })
	},
})
```

Sending a `Connection` moves it (`Sending.moves` on `HandleKind` `24`). The sender's copy answers `Closed` from then on. Nothing differs from Windows.

## Host work

The move itself, the ledger of who holds a handle and what happens to a handle in a request cancelled while queued, belong to "Send a process or connection between the page and a job". This issue is what a connection adds.

- The `TcpState` record (`host/core/TcpState.swift`) travels with the handle: its inbox, its outstanding receive and what the peer did. Bytes that arrive while the page or a queued request holds the connection stay in the inbox for the next job. Once the inbox holds 1 MiB no further receive is issued, so TCP's own flow control holds the server back.
- A completion sets the connection's event (`zl_event_set`), and only the job that holds the connection can be parked at it. While no job holds it nothing is parked: the result waits in `TcpState` and the event stays set, and the next holder's first call checks the record under lock before calling `zl_event_wait`. The holder is changed under the record's lock on the thread that performs the move.
- A connection with a call in flight is pinned, and "Send a process or connection between the page and a job" refuses to send a pinned resource (`Lost(Contract)`). A job cannot be inside a call on a connection and answer with it at once, so Roc never meets that refusal; it guards the host. A receive that a timed-out read left outstanding is not a call in flight: the connection moves with it, and its bytes reach the inbox for the next holder.
- The peer may end the connection while the page holds it. The next job's read drains the inbox and answers `Closed`, and the app connects again.
- A stop of the job that used to hold a connection does not cancel it. A stop of the job that holds it now force-cancels it (`nw_connection_force_cancel`), and the page's cell then holds a dead handle.
- Calling `read!`, `write!`, `start_tls!`, `close!`, or draining `chunks`/`lines` on the page (or inside `prepare!`) answers `WrongContext` (`254`). When the page drops a connection, `close()` runs on the main thread and calls `nw_connection_cancel`, which does not wait.
- A connection that arrives in a job counts toward that job's 16 (`Lost(ResourceLimit)` if a request transfers more than 16 connections to one job, closing transferred handles cleanly) and stays inside the app's 64.
- The deadlines are per call, so a connection that waited an hour in a cell has its full `io_timeout` for the next read.

A connection opened with `upgrade: StartTls` moves in either `PlainUpgradable` or `Protected` phase (`Upgrading` is impossible because `start_tls!` pins the slot). No symbol joins the catalog.

## Modelling

Quint. `models/tcp_connection.qnt` gains a holder (`Page`, a queued request or a job) and the actions `sendToJob`, `startJob`, `answerToPage`, `cancelQueued`, `pageDrop` and `stopHolder`. The queue's completions interleave with every one of them. It checks, beside the invariants it has:

- `invOneHolder`: a connection is held by the page, one queued request or one job, and by no two;
- `invWakeGoesToHolder`: only the job that holds a connection is ever parked at its event, and a completion that finds no job parked leaves the event set and its result in the record;
- `invNoMoveWhilePinned`: a connection moves only while no call is in flight on it, and it may move with a receive outstanding;
- `invBytesInOrderOnce` across moves: what successive holders read, taken together, is a prefix of what the peer sent;
- `invIdleInboxBounded`: while no job holds the connection, the inbox stays within its bound and at most one receive is outstanding;
- `invStopHitsCurrentHolder`: a stop set on a job cancels only connections that job holds;
- `invCancelledRequestCloses`: a connection in a request cancelled while queued is cancelled once.

Witness runs to keep: `bytesArriveWhilePageHoldsTest`, `peerEndsWhilePageHoldsTest`, `completionRacesMoveTest`, `stopOldHolderAfterMoveTest`, `cancelWhileQueuedClosesTest`, `useAfterSendAnswersClosedTest`. `host/tests/TcpConnectionModelTests.swift` gains the same actions and the six witness runs as cases of the same names. The general rules of a moved handle are modelled once, in `models/handle_table.qnt`, by "Send a process or connection between the page and a job".

Validated from captures, as the model already is. Under `ROC_HOST_OBSERVE=lossless`, `sendToJob`, `cancelQueued` and `pageDrop` are recorded on the main thread and `startJob` on the executor running the job that takes the request. An answer that carries a connection is a split crossing: that executor records `answerPosted` before it hops, and the main thread records `answerToPage` when the hop runs. The queue's completions are recorded as before, each with the holder it found, or `0` for none. `restore` and `matches` gain the holder. Captures come from the host tests against a local listener, which move a real connection while bytes arrive, and from the fixture's reuse spec.

roc-star. `tests/star/tcp/correctness.roc` gains one property: a generated record that holds a `Connection` among other fields encodes to one attachment and decodes to a record whose `Connection` is equal by `is_eq`, and rejects mismatched handle kinds (`WrongKind`). `tests/star/tcp/perf.roc` gains one `Bench.workload`, encoding an answer that carries a `Connection` beside n lines of text, `max_growth: Linear` over 64 to 65,536. With no example there is no app suite to extend.

## Tests

Every connection in these specs of `tests/apps/tcp` is replayed from a fixture.

- `(expect-connections :open 1)` is a new expectation that reads how many connections the host holds open.
- A fixture with two requests and two responses in one `connection` block: the spec checks twice and expects one open connection and the second response.
- A fixture whose block ends after the first response: the second check shows `Closed`, then reconnects with the next block.
- A spec stops a check mid-read and expects no open connection, and tests dropping a `Connection` on the page (`(expect-connections :open 0)`).
- The fixture sends a `Connection` and then uses its own copy, and shows `Closed`.
- `host/tests/TcpTests.swift` covers receiving bytes while the connection rests on the page, sending >16 `Connection` handles in one request (`Lost(ResourceLimit)` with zero leaks), and moving a `StartTls` connection both before and after upgrade.

## Documentation

- `docs/services.adoc`, "TCP and TLS" (reference): a `Connection` can be answered and sent, sending moves it, bytes that arrive between jobs wait for the next read, and what `Closed` means after a move, a stop or the server's own close.
- `docs/connections.adoc`, "Talk to a server over TCP" (how-to), gains "Keep a connection between jobs": answer with the connection, keep it in a cell, send it with the next request, connect again on `Closed`. Its code is included from `tests/apps/tcp/src/` with `// spec:`.
- `docs/specs.adoc`, "Expectations" (reference): `expect-connections`.
- `docs/architecture-services.adoc`, "TCP and TLS" (explanation): the record's holder, who can be parked at the event, why a pinned connection cannot move and an outstanding receive can, and who cancels in each case; the state diagram gains the holder.
- Release notes: "A `Tcp.Connection` can travel in a job's request and answer, so an app keeps a connection across jobs."

## Examples

This ships with a fixture and no example. The fixture `tests/apps/tcp` gains Send Again: it keeps the connection in the page after the first request, sends the next one on it, shows how many requests the connection has carried, and connects again when the server has closed it. The task is the code "Keep a connection between jobs" includes, with comments that say why the connection is returned in the answer and why a stopped request drops it.

## Decisions

- Allow moving connections that have an outstanding `nw_connection_receive`, while forbidding moves when a call is pinned. Network.framework cannot cancel a single receive independently of closing the connection, so an unpinned receive left behind by a timed-out `read!` travels safely in `TcpState` into the inbox for the next holder, whereas an active call pins the slot and cannot move.

## Performance

- **What can grow:** requests sent on one connection, bytes waiting while the page holds it and connections held. Moving one must cost the same whatever its inbox holds, and a resting connection costs no thread, turn or wakeup.
- **Record:** the reuse, closed and cancel specs in `tests/apps/tcp`. Add a scenario in `bench/app` that sends 1, 10 and 100 requests on one kept connection, and one that holds 1, 8 and 64 idle.
- **Expected cost:** one connect for the session, checked with `(expect-connections :open 1)`. Each request is one job and one answer turn with one handle moved, and the hundredth allocates what the first did. The inbox stops at 1 MiB and is never copied by a move.
- **Look for:** the inbox copied on each move, a new event or queue for each holder, and a reconnect after every superseded request.
- **Queries:** `workers`, `turns`, `allocations`, `resources` (threads and CPU at rest) and `transitions` for connects and moves.

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `Tcp.Connection` exposes derived `is_eq : _`, `encoder_for`, and `parser_for` matching `HandleWire` for handle kind `24` (`Sending.moves`).
- [ ] `host/effects/Tcp.swift`, `host/core/TcpState.swift`, and `host/workers/Workers.swift` reject moving pinned connections (`Lost(Contract)`), enforce the 16-per-job / 64-per-app caps on move, preserve buffered inbox bytes and outstanding receives across moves, support moving `StartTls` connections in `PlainUpgradable` or `Protected` phases, return `Closed` on use-after-move and `WrongContext` (`254`) on page calls, and cancel without blocking on page drop.
- [ ] `models/tcp_connection.qnt` passes `quint test` and `quint run --mbt` (all 7 new invariants and 6 witnesses); `host/tests/TcpConnectionModelTests.swift` and `host/tests/TcpTests.swift` pass under plain/ASan/TSan; capture validation passes on loopback host tests and `tests/apps/tcp`.
- [ ] `tests/star/tcp/{correctness,perf}.roc` (`max_growth: Linear`), `cli/Spec.roc` / `scripts/src/Spec.roc` (`expect-connections`), and `tests/apps/tcp` specs pass; `docs/services.adoc`, `docs/connections.adoc`, `docs/specs.adoc`, `docs/architecture-services.adoc`, and release notes are updated; `blueprint run check` and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- Windows precedent (`roc-native-windows`): `platform/Tcp.roc` (`encoder_for`, `parser_for`), `platform/HandleWire.roc`, `docs/apps.adoc` ("Reuse a connection"), `examples/tcp/README.md`, `examples/tcp/tests/fixtures/reuse.tcp`, `models/host_handles.qnt`.
