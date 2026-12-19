---
title: Stop a worker job that never allocates or calls the host
area: workers
kind: feature
size: M
depends_on: ["Let a worker job wait without holding a pool slot", "Build the Zig worker runtime on zio into libhost.a", "Model the worker pool's placement, cancel and timeout in Quint", "Validate logs of real host runs against the Quint models"]
needs_roc_signals_release: no
touches: [host/zig/include/zl.h, host/zig/src/stop.zig, host/Workers.swift, host/Runtime.swift, glue/SwiftGlue.roc, host/roc_swift_abi.h, host/RocGlue.swift, models/worker_pool.qnt, host/tests/WorkerPoolModelTests.swift, bench/workers, tests/apps/workers, examples/mandelbrot, docs/architecture-services.adoc, docs/ui.adoc]
---

Once this lands, `timeout: Ms(n)` and `on_cancel: Stop` end any job within
about 20 ms, whatever its code is doing. Today the stop flag is read only
when the job allocates or calls a hosted function
(`host/Workers.swift:213`), so a loop that does neither runs on. Its slot
has already left the pool (`host/Workers.swift:1126`), but it keeps a core
busy and its heap allocated until the app quits, and every later cancel or
timeout of such a job adds another. `docs/architecture.adoc:1217` records
this as a known cost. On coroutines the cost is worse: a job that spins
holds one of the few executors every other job shares.

This issue has no author-facing API. `Worker.TaskProps` keeps its fields.

## Host work

Windows stops such a job with a ticker thread that interrupts the worker
(roc-native-windows `docs/architecture.adoc`, "Stopping a job that never
yields"). Here a signal sent to the executor that runs the job does it.
The spike ran this on coroutine stacks, standalone: 7 of 7 spinning jobs
unwound, 73 µs at the median from the request, and the executors ran jobs
afterwards. The real host does not have it yet.

A stop takes one of three paths, by where the job is:

- Parked in a wait. The wait returns "stopped" and the hosted function
  unwinds, as "Let a worker job wait without holding a pool slot"
  describes. No signal is involved.
- Running, and it allocates or calls the host. It sees the flag there, as
  today. The spike measured 1 µs at the median.
- Running, and it does neither. This issue.

The main thread sets the job's stop flag, asks the runtime which executor
is running the instance (a lookup this issue adds to `zl.h`), and sends that thread `SIGUSR1` with
`pthread_kill`. One handler is installed at startup with `sigaction`,
`SA_RESTART` and `SA_NODEFER`. It runs on the executor and unwinds with
`_longjmp` to the job's guard only when all four hold: the executor is
running an instance, that instance's stop flag is set, a guarded call is
in progress, and the instance is executing Roc code. Otherwise it returns.

A job may move between the lookup and the signal. The signal then lands on
an executor that runs another job or none, the handler sees a clear stop
flag and returns, and nothing is harmed. While a stopped job has not
reported its unwind the main thread looks it up and signals again every
10 ms. Executors live as long as the process, so there is never a signal
to a thread that has ended.

"Executing Roc code" is a word in the instance's context, `inRoc`, kept by
the code at the boundary and nothing else:

- The generated `roc_guarded_<symbol>` trampoline
  (`host/roc_swift_abi.h:107`) sets it just before it calls the Roc symbol
  and clears it when the symbol returns.
- Every function Roc calls clears it on entry and sets it as its last act:
  `roc_alloc`, `roc_dealloc`, `roc_realloc`, `roc_dbg`, `roc_expect_failed`
  and `roc_crashed` (`host/Runtime.swift:16` to `:101`), each exported
  `roc_task_*` function, and each hosted function the runtime defines.
  A Swift one becomes a thin outer function that holds only plain values
  around an `@inline(never)` inner one, so Swift releases nothing after
  the word is set. SwiftGlue writes the outer function for the hosted
  exports; `Runtime.swift` gets the six by hand.

The outer functions also read the stop flag on the way back to Roc. Today
the flag is read only on the way in (`host/Workers.swift:131`, `:147`), so
a stop that arrives during a hosted call is missed if the job never calls
again.

Unwinding from the handler is safe for the reason
`docs/architecture.adoc:1199` already gives: when `inRoc` is set, every
frame between the jump point and the handler is Roc's, Roc frames own
nothing but allocations in the instance's list, and the whole list is
freed. The handler never unwinds while the thread is inside `malloc`, the
runtime or any Swift frame. `SA_NODEFER` leaves the signal unblocked after
`_longjmp`, which does not restore the signal mask. The handler uses no
alternate stack: it runs on the job's own stack, which is committed in
full.

After the unwind the instance discards its heap, closes its handles and
ends, and its stack goes back to the runtime.

"Preempt a job that computes past its slice" also interrupts a job that is
executing Roc code. It has a signal of its own, `SIGUSR2`, and reads this
issue's `inRoc` word. A stop asked of a job that is preempted at that
moment sends no signal: the job unwinds when it is next resumed.

Catalog: nothing new. `_pthread_kill` and `_sigaction` are among the
symbols the runtime's issue adds.

## Modelling

Quint, validated from captures. `models/worker_pool.qnt` gains the stop of
a running job. State: each job's stop flag and its depth (in Roc, or in
the host), and the signals in flight.

Actions: `stopRequest(j)`, `signal(j, t)` (the main thread sends to the
executor it looked up), `interrupt(t)` (the handler runs on executor `t`,
which by then may run `j`, another job or none), `enterHost(j)` and
`leaveHost(j)` (the boundary, with the flag read on the way back),
`resend(j)`, and `stopped(j, t, by)` with `by` a wait, a check or the
signal.

Invariants:

- `invUnwindOnlyInRoc`: `interrupt` unwinds only a job whose depth is "in
  Roc" and whose flag is set;
- `invNothingOwnedAtUnwind`: at the unwind the job holds no lock and no
  host frame;
- `invSignalElsewhereHarmless`: an `interrupt` on an executor that runs
  another job or none changes nothing;
- `invNoLostStop`: while a job's flag is set and it has not ended, a
  signal is in flight, a resend is due, or the job is on a path that reads
  the flag;
- `invOneOutcome`: a stop and a finish that race give the engine one
  result;
- `invHeapFreedOnce`.

Witness runs: `stopInRocTest`, `stopDuringHostedCallTest`,
`jobMovesBeforeSignalLandsTest`, `signalLandsOnAnotherJobTest`,
`finishRacesStopTest`, `signalAfterFinishTest`.

What the host records: `stopRequest` and `signal` on the main thread, and
`stopped` with its `by` on the executor where the job lands at its guard.
The handler records nothing, since it may do only what is safe in a signal
handler; an `interrupt` that returns leaves no record and the model needs
none. The stop is the crossing that is split: `stopRequest` is posted and
`stopped` is delivered. Captures come from the three specs below and from
the `stop` bench at 200 jobs.

From Windows, as precedent: the depth protocol, the late interrupt
(`enterRocLowerThenRecheckAndLateApcTest`) and `invNothingOwnedAtSwitch`
of `roc-native-windows/models/worker_preempt.qnt`.

Host test. `host/tests/WorkerPoolModelTests.swift` gains the witness runs
as cases against real executors, with jobs that are C functions (one
spins, one allocates in a loop, one sits in a hosted call), and a walk
that sends stops at random points.

roc-star. None: this issue has no Roc.

## Tests

`tests/apps/workers` holds a task whose `run!` loops without allocating,
and a spec for each way of ending it:

- cancelled: `(click (button "Cancel"))`, `(await-work)`, then
  `(expect-workers :stopped 1 :live 0)`;
- timed out: the result is `Timeout` and the same counts hold;
- stopped inside `file.contents!()` on a 64 MiB fixture: the app keeps
  running and the file's descriptor is closed.

`(await-work)` waits for stopped instances to end as well as for answers,
so a spec fails if a job is still spinning after 30 seconds.

Host tests: as many spinning jobs as executors all unwind and the
executors then run a job each; a job that allocates in a tight loop is
signalled a million times and its heap is intact when it ends.

The `stop` scenario joins `bench/workers/`. In the gate, small, by count:
every spinner unwound, a job ran on each executor afterwards, nothing left
live after parked jobs were stopped. Reported: the time from request to
unwind for a spinning, an allocating and a parked job (73 µs, 1 µs and
13 µs a job in the spike).

Unknown, and what settles it: whether the handler's four checks hold up in
the real host, where `roc_alloc` is Swift. The spike's handler ran against
a Zig allocator. The million-signal test above settles it.

## Documentation

- `docs/architecture-services.adoc`, "Workers", "Containment" (explanation):
  replace item 4 ("A stop never interrupts the host", with its stated
  cost) with the three paths of a stop, the signal and the `inRoc` word.
- `docs/ui.adoc`, "Workers" (reference): a stop takes effect within about
  20 ms, even in a loop that never allocates.
- Release notes: "A cancelled or timed-out job now stops even when it
  never allocates. The host handles `SIGUSR1`."

## Examples

Mandelbrot (`examples/mandelbrot`). Its bands compute into a preallocated
buffer, so their inner loop never allocates, and every pan or zoom cancels
the bands in flight. With this issue a pan at the highest detail frees its
executors within about 20 ms; without it each cancelled band would spin to
its end. The band's loop carries a comment that says it never calls the
host and that a cancel stops it all the same, which is what a reader
adapting it needs to know. The spinning, crashing and timing-out tasks of
today's `examples/workers` are coverage and live in `tests/apps/workers`.

## Open questions

- Which signal? `SIGUSR1` is recommended. Roc app code cannot install a
  handler, and the host's only other signal is the preemption's
  `SIGUSR2`. If another process sends the
  app `SIGUSR1`, the handler returns on every thread that is not running a
  stopped job.

## References

- The spike: `plans/spike/worker-coroutines.md`,
  stage A ("The stop signal on a coroutine stack"), bench 7 and "Stop".
- roc-native-windows `docs/architecture.adoc`, "Stopping a job that never
  yields"; `host/src/effects/preempt.rs`; `models/worker_preempt.qnt`.
- `sigaction(2)` and `pthread_kill(2)`, this system's manual pages.
