---
title: Let a worker job wait without holding a pool slot
area: workers
kind: feature
size: L
depends_on: ["Build the Zig worker runtime on zio into libhost.a", "Model the worker pool's placement, cancel and timeout in Quint", "Write the host's standing rules and layout into the architecture chapter", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Split Workers.swift so a hosted effect family is one file"]
needs_roc_signals_release: no
touches: [platform/System.roc, platform/WaitHost.roc, platform/main.roc, platform/Engine.roc, glue/SwiftGlue.roc, scripts/src/Build.roc, host/roc_swift_abi.h, host/RocGlueCore.swift, host/RocGlueWorkers.swift, host/bridging.h, host/zig/include/zl.h, host/zig/src/wait.zig, host/zig/src/timers.zig (new), host/zig/src/jobs.zig (new), host/workers/WorkerMailbox.swift (new), host/workers/WorkerWaits.swift (new), host/workers/WorkerThread.swift, host/workers/WorkerContext.swift, host/workers/WorkPool.swift, host/abi/Runtime.swift, host/interfaces.json, models/worker_pool.qnt, host/tests/WorkerPoolModelTests.swift, host/tests/WorkerWaitTests.swift (new), host/observe/, observatory/queries/, tests/star/host/WaitHost.roc, bench/app/, tests/apps/worker-waits/ (new), cli/Spec.roc, scripts/src/Spec.roc, docs/architecture.adoc, docs/services.adoc, docs/architecture-services.adoc, docs/specs.adoc, docs/captures.adoc, docs/extending.adoc, docs/checking.adoc, docs/conventions.adoc, docs/wire-numbers.adoc, AGENTS.md]
---

Once this lands a job can call an effect that waits, and while it waits it
holds no thread and no pool place. 10,000 jobs can wait at once, which is
Windows' number (roc-native-windows
`host/crates/host-scheduler/src/scheduler.rs:54`). `System.sleep!` is the
first such effect; sockets, child processes and streaming tasks wait the
same way in later issues. Today a job's effects are seven synchronous file
calls (`platform/main.roc:39`), the manual says a job cannot wait
(`docs/services.adoc`), and every worker instance is a thread of its own
(`host/workers/WorkerThread.swift`). A process may hold 4,096 threads, and
past that the host loses jobs without a word: in the spike, 10,000 jobs
posted to the thread pool gave 4,088 answers and 5,912 jobs that never ran.

A worker instance now runs on a coroutine of the Zig `0.17.1` / `zio`
runtime that "Build the Zig worker runtime on zio into libhost.a" adds.
The spike that settled this held 10,000 jobs waiting in a hosted call in
the real host on 15 threads, at about 26 KiB each, and all 10,000
answered. Ten thousand answers that arrive at the page together still
freeze it, until "Deliver worker answers in batches" lands.

## Proposed API

```roc
System := [].{
	## In a worker task, wait at least `ms` milliseconds. Values above
	## `4_294_967_295` (about 49.7 days) clamp to `4_294_967_295`, and `0`
	## yields to ready jobs and returns once rescheduled. Other jobs run
	## meanwhile. The page and a worker preparation get `WrongContext`
	## immediately and nothing waits.
	sleep! : U64 => Try({}, [WrongContext])
}

## Wait longer before each retry: 250 ms, then 500 ms, then 750 ms.
back_off! : U64 => Try({}, [WrongContext])
back_off! = |attempt| System.sleep!(250 * attempt)
```

The name and shape are Windows' (`platform/System.roc`, `sleep!`).
`WaitHost.sleep! : U64 => U8`, bound as `roc_wait_sleep` (the
`roc_wait_` prefix in `docs/wire-numbers.adoc`), clamps durations above
`4_294_967_295` (`U32` max) to `4_294_967_295` before multiplying to
nanoseconds so `u64` arithmetic in Zig never overflows, treats `0` as a
valid immediate yield/wake cycle (still returning `WrongContext` outside a
task), and decodes host byte `254` to `Err(WrongContext)`. Only
`System.roc` imports `WaitHost`.

## Host work

### An instance is a coroutine

A worker instance's loop (`WorkerThread.main` in
`host/workers/WorkerThread.swift`) runs on a `zio` coroutine the runtime
starts, replacing `Thread`. The runtime has a fixed set of executor
threads and steals work between them. An instance is in one place at a
time: it runs on one executor, and after a wait it may resume on another.
In the spike 7,158 of 10,000 woken jobs resumed on a thread other than the
one they parked on.

What follows from that, each tried in the spike:

- The instance's heap, handle table (`host/core/HandleTable.swift`) and
  jump buffer are already the instance's own. Only the thread key in
  `host/workers/WorkerContext.swift` goes. The runtime knows which
  coroutine each executor is running, and `WorkerContext.current` reads
  `zl_current()` via `host/bridging.h`. Nothing in Swift sets or clears a
  key around a park. With 10,000 instances on 7 executors no allocation
  reached another instance's heap.
- An idle instance waits for its next order at an event, parked. The
  `NSCondition` mailbox goes, and an idle instance holds no thread
  either.
- A job's stack is 64 MiB, as a worker thread's is today, reserved and
  committed at once, so no fault handler grows it (which stops around 84%
  of reservation in `zio` and breaks signal delivery near the stack edge)
  and all of it can be used. Preemption later requires this, since a
  signal's frame is pushed on the job's own stack. 10,000 such stacks took
  628 GiB of address space and 32.7 KiB of resident memory each. A job
  that runs off the end of its stack ends the process, as it does today.
- The guarded call's `_setjmp` and `_longjmp` work on a coroutine's stack
  and across threads: all 10,000 stopped waiters in the spike unwound on
  a jump buffer set on another thread.

### Hosted functions that wait are written in Zig

A hosted function that waits is a Zig function in `host/zig/src/`, so the
stack at a park is Roc's frames and Zig's and no Swift frame of a hosted
function. `glue/SwiftGlue.roc` gains a list of hosted modules the runtime
defines (`hosted_zig` / excluded from `RocHostedFunctions`); for those it
declares the C symbol in `host/roc_swift_abi.h` and leaves it out of
the generated `RocHostedFunctions` protocol. `WaitHost` is the first, and
`blueprint run build -- glue` regenerates `host/roc_swift_abi.h`,
`host/RocGlueCore.swift`, and `host/RocGlueWorkers.swift`.

The runtime gives a hosted function two waits. This issue declares them
in `host/zig/include/zl.h`, the one header Swift and Zig share via
`host/bridging.h` (verified at compile time by `src/zl.zig`), alongside
`zl_event_new`, `zl_event_free` and `zl_cancel`, which stops a coroutine
from `@MainActor`.

```c
// On the job's coroutine. 0: the wait ended. 1: the job was stopped.
// 2: the deadline passed (0 = poll without waiting; UINT64_MAX = no deadline).
uint8_t zl_sleep(uint64_t ms);
uint8_t zl_event_wait(zl_event *event, uint64_t deadline_ms);

// From any thread: the main thread, a dispatch queue, a completion handler.
void zl_event_set(zl_event *event);
```

A hosted function's Swift half needs an owner for such an event, because a
callback can still be in flight when the resource closes. `System.sleep!` has
no Swift half, so that owner arrives with its first user, "Stream updates from
a worker task to the page". This issue makes `zl_event_free` safe to call from
any thread and never waiting, which the owner relies on.

Every wait in the host is one of the two. Whatever knows that the thing a
job waits for is ready sets the job's event: a Network.framework
completion handler, a Dispatch source on a descriptor or a child process,
the main thread for a stream. The runtime's own event loop is asked to
watch no descriptor, because closing one through it parks the job that
closes it.

One timer thread serves every sleep and deadline. It holds them in one heap
and waits for the nearest, so it wakes when a wait ends and at no other
time. zio's own timer lives on the executor that armed it, and there a job
that computes would delay every sleep armed beside it.

The contract every waiting hosted function keeps:

- It answers `WrongContext` (byte `254` in `docs/wire-numbers.adoc`) on
  the page (`zl_current() == NULL`) and inside `prepare!` (checked via a
  job-entry mode field on `WorkerContext`), waiting only inside a task.
- An event is sticky: a `zl_event_set` before `zl_event_wait` is not lost.
- A wait returns one cause. On `1` the function unwinds the job with
  `_longjmp` to its guard and never returns to Roc.
- Work that is Swift's is started and collected by Swift functions that
  return before the park, declared in `host/zig/include/zl.h` and checked
  by `Build.defined_for_zig`. Network.framework is the case: the Zig
  function asks Swift to start a receive, parks at an event, and the
  completion handler on its dispatch queue sets the event. Sockets and TLS
  stay Network.framework's.
- A handle it uses is pinned for the wait ("Give a job's handles kinds,
  caps and a close when the job ends").

A hosted function that blocks its thread, as a file read does, holds an
executor for as long as it blocks, and neither a stop nor a slice reaches
it until it returns. Such a call is kept short or given its own way to
stop, and `docs/architecture-services.adoc` lists each one.

Rule 13 checks (`scripts/src/Build.roc`): `Build.parking` gains
`_zl_sleep` and `_zl_event_wait`, rejecting any Swift object that imports
them, and `Build.beneath_roc` gains `WorkerThread.o`, rejecting
`__objc_autoreleasePoolPush`, `_os_unfair_lock_lock`,
`_pthread_getspecific`, `_pthread_self`, and `_OBJC_CLASS_$_NSThread`.
Review verifies no `swift_beginAccess` exclusive access or cached C
thread-local crosses a Roc call inside `WorkerThread.swift`.

`wait.zig` uses `zio` sleep and `Event` primitives already linked into
`libzl.a` under `host/interfaces.json`'s 64 entries from `19-zig-worker-runtime.md`
(plus any symbol named by `scripts/build.roc`'s audit, added with POSIX
man-page evidence).

### What the pool counts

`limit` is the number of jobs that may be runnable, with today's value and today's
switches in `Settings.current` (`host/core/Settings.swift`):
`max(1, min(8, cores - 1))`, `ROC_WORKERS` (`1...64`) and a spec's
`(worker-pool N)`. It no longer bounds instances. The
runtime has `2 * limit + 2` executors, so that a job that blocks its thread
in a file read, or a woken job while others compute, still finds one.

- A queued job starts while fewer than `limit` jobs are runnable. A job is
  runnable from its start to its end, less the time it waits.
- A job that waits stops counting, so a queued job starts in its place.
- A woken job is runnable at once, whatever the count. It holds its
  instance already, so letting it run costs no memory.
- If woken jobs keep the count at `limit`, a queued job is still started
  after every four resumes (Windows' `READY_BURST`, `scheduler.rs:57`).
- At most 10,000 jobs wait uncounted. Past that a waiting job keeps
  counting, which slows new starts and refuses nothing.

More jobs can be runnable than there are executors. Until "Preempt a job
that computes past its slice" lands, a woken job then runs when a
computing job next calls the host or ends (CPU-bound jobs filling all
executors starve waiters until preemption lands).

An app that wants thousands of jobs in flight raises its program's
`max_inflight`, which the engine sets to 32 (`platform/Engine.roc`).

### Stopping a waiting job

`CANCEL`, a timeout and the app quitting stop a waiting job as they stop a
running one (`host/workers/WorkPool.swift`): `@MainActor` sets the job's
stop flag and cancels the coroutine (`zl_cancel`), the wait returns `1`,
and the job unwinds, discards its heap and closes its handles. The job's
timer on `@MainActor` is unchanged, so a timeout counts the time spent
waiting. The spike stopped 3,000 parked jobs of the real host by leaving
their screen, and standalone it freed 10,000 that each held four handles and
a list of a thousand strings.

### A job that cannot start

Today `thread.start()` fails without a sign at the thread limit. From now
on an instance that cannot be started (its stack cannot be reserved)
answers its job `Lost` with the fault `ResourceLimit` (`2`) and the
sentence `"the host could not start a worker for this job"`, printed as
every worker fault is and counted under `:lost` in `expect-workers`.

### Why Swift's `async` and `await` cannot park a Roc job

The host uses Swift's own concurrency where it can. This is why it cannot
here, and why the runtime is Zig.

```
The stack while `System.sleep!` waits, newest frame first:

  roc_wait_sleep               the hosted function Roc calls
  the task's closure           Roc's compiled code
  the job's entry point        Roc's compiled code
  roc_guarded_roc_engine_work  C: the guarded call and its _setjmp
  WorkerThread.run             Swift, synchronous
```

`await` frees a thread only for frames the Swift compiler built to be set
aside. It compiles an `async` function into pieces that keep their
variables in memory the task owns, so at a suspension point nothing of the
function is left on the thread's stack. SE-0296 says it so: "asynchronous
functions are able to completely give up that stack and use their own,
separate storage".

Roc's frames are ordinary machine-code frames that exist only on that
stack, and Roc calls a hosted function as a C function that returns its
answer. A hosted function is therefore synchronous, and the compiler
refuses both ways of making it wait:

```
error: 'async' call in a function that does not support concurrency
error: @_cdecl global function cannot be asynchronous
```

What Swift concurrency can do is start a `Task` for the wait and block the
job's thread until it finishes. A prototype ran that, and every waiting
job kept its thread: `pthread_create` refused the 4,090th job. A custom
executor chooses which thread runs a task and cannot set aside frames
Swift did not build: on an actor whose executor was one thread, a call
sent while a job waited inside a hosted function ran only after that wait,
and ran at once when the wait was an `async` method with no Roc frames
beneath it. A job cannot block on Swift's shared pool either, which has one thread
a core.

So Roc's frames have to be on a stack that belongs to the job, which is a
stackful coroutine. Swift has none. Windows uses fibers, and this host
uses zio's coroutines.

## Modelling

Quint, validated from captures. `models/worker_pool.qnt` grows the waiting
half of the spike's model (`spike/models/worker_wait.qnt` in its
worktree), whose invariants held over the logs of four benches.

New state: a job's phase gains `parked` with its cause, each executor's
running job, and the count of waiting jobs. New actions, the host's names:
`park(j, cause, t)`, `wake(j)` and `resume(j, t)`.

New invariants:

- `invParkedHoldsNoThread`: no executor runs a parked job;
- `invOneThreadOneJob`: an executor runs one job and a job is on one
  executor;
- `invNoLostWake`: a wake before the park, or at any step after it, ends
  the wait;
- `invOneCausePerWait`: a wait returns one cause, and a stop wins;
- `invStopNeverReturnsToRoc`: after a stop the job's next step is
  `stopped`;
- `invStartsBounded`: no queued job starts while `limit` jobs are
  runnable, except under the quota;
- `invQueuedNotStarved`: after four resumes in a row a waiting queued job
  starts;
- `invWaitingBounded`: uncounted waiting jobs never exceed the cap.

Witness runs: the spike's `parkFreesThreadTest`, `wakeBeforeParkTest`,
`parkedJobStoppedTest` and `stopEndsGateWaitTest`, and
`wakeRacesDeadlineTest`, `queuedJobStartsWhileOtherSleepsTest`,
`capFullKeepsCountingTest`, `fourResumesThenOneQueuedTest`.

What the host records, through `Observe.transition` under
`ROC_HOST_OBSERVE=lossless`:

| Transition | Recorded on |
|---|---|
| `park`, `resume` | the executor running the job, by the runtime |
| `wake` | the thread that sets the event: the main thread, a dispatch queue, the runtime's timer |
| `stopRequest` | the main thread |
| `stopped` | the executor on which the job unwinds |

Two crossings are split. A wake is `wake` where it is posted and `resume`
where it is delivered. A stop is `stopRequest` and `stopped`. A completion
handler and the runtime's timer never wait for the recorder: a record is
one atomic add and a store into memory reserved up front. Every kind of wait records its wake. The
spike's trace recorded wakes for events only, so its "no lost wake" was
never checked for a sleep or a socket. The model takes its bounds as
constants (`JOBS`, `EXECUTORS`, `LIMIT`, `WAITING_CAP`) and defines
`restore` and `matches`.

Captures come from the specs of `tests/apps/worker-waits` and Checksum's
Check Signature spec once `Cmd` lands.
The spike's findings bound them. A capture holds at most 200 jobs, because
checking keeps memory for each job at each step. A log is cut into chunks of 100 to 2,000 steps at seam
states. A chunk is run as a tree of 16-step runs, because a flat chain of
`.then()` failed at 100 steps.

From Windows, as precedent: `roc-native-windows/models/worker_scheduler.qnt`
(`enterWait`, `woken`, `readmitReady`, `invReadyQuota`) and the wait yield
of `roc-native-windows/models/worker_preempt.qnt`. Its latch model,
`host_reactor.qnt`, has no counterpart: zio's event is the latch, and the
model treats a wake as one step.

Host test. `host/tests/WorkerPoolModelTests.swift` replays traces the model
generates against the real pool type with real jobs (C functions that call
the waits), restates each witness run as a case of the same name, and runs
a seeded walk. `wakeBeforeParkTest` matters most there: no log of the
spike held a wake before its park.

roc-star. `System.sleep!` decodes one byte, so it has no suite of its own.
This issue adds `tests/star/host/WaitHost.roc`, the stand-in for the
hosted module that crashes if called, so later suites can load
`System.roc` (roc-native-windows `tests/star/host/WaitHost.roc`).

## Tests

A fixture app, `tests/apps/worker-waits`, has a `nap` task that sleeps and
answers. Specs, each with `(worker-pool 1)`:

- four naps and one compute job: the compute job answers while
  `(expect-workers :waiting 4)` still holds, then all five answer;
- a nap cancelled while it sleeps: `:stopped 1`, and the next job runs;
- a nap with a `timeout` shorter than its sleep answers `Timeout`;
- `sleep!` called from a preparation answers `WrongContext`.

`expect-workers` gains `:waiting`. A sleep takes real time in a spec, as on
Windows, so the specs keep them short. Every example's specs run on
coroutines in the gate from this issue on.

**Below AppKit.** Some of this cannot be judged from an app: 10,000 jobs
waiting at once, which no page asks for, a wake set before its park, a stack
that cannot be reserved, and the sanitizers. The host tests do it with jobs
that are C functions and with the real pool, and `zig build test` does it for
the waits and the timer alone. They check counts: 10,000 naps wait on fewer
than 40 threads, all of them answer and nothing is left live. Nothing here
needs a second Roc platform or a Zig host, so the spike's benches do not
move into the repository.

**The bench.** A scenario `waits` in `bench/app` starts 16, 64 and 256 jobs
that wait, stops them and starts them again, and its captures are judged for
growth. A page that starts 10,000 jobs belongs to "Deliver worker answers in
batches".

**What the recordings lack.** The capture knows only the threads that
register with the recorder. This issue adds to each row of `samples` the
threads the process has (`threads_os`) and the times it has been woken from
idle so far (`idle_wakeups`), both from the system's own counts for the
process, and a worker job's count of waits to `worker_jobs`. `resources` and
`workers` show them. `growth` compares `threads_os` at its highest in the
step, and the allocations and bytes of the worker jobs that started in it,
which it leaves out today. The later worker plans rest on that. The schema
version goes up once.

What is still unknown, and what settles it:

- Whether memory returns after a burst. zio keeps a pool of stacks. The
  `waits` capture shows the footprint after the last job has ended. If it
  stays high, the fix belongs in zio's `stack_pool.zig`.
- Intel (`x86_64-macos`): the runtime cross-compiles, and the Intel CI job's
  host tests settle live execution.
- What a debugger and a crash report show. Parked coroutines are not system
  threads, so both show only the jobs that run. `docs/checking.adoc` records
  the observed output.

## Documentation

- `docs/architecture-services.adoc`, "Workers" (explanation): "Instances,
  heaps and threads" becomes "Instances, heaps and coroutines" (one place
  at a time, `zl_current()`, 64 MiB committed-whole stack, Mermaid state
  diagram of `queued`, `running`, `parked`, `woken`, `ended`), plus "Why a
  job is not an `async` function".
- `docs/architecture.adoc`, "Effects and threads" (explanation): "Effects
  that wait" (the two waits, `WrongContext` `254`, `limit`, cap of
  10,000, and the list of executor-blocking calls). Rule 13 loses its
  `from ...` mark.
- `docs/services.adoc`, "Workers" > "What a job may do" (reference):
  replace "A job cannot wait for a timer" with `System.sleep!`, its
  `4_294_967_295` clamp, `0` yield behavior, `WrongContext`, and
  `max_inflight`.
- `docs/specs.adoc`, "Expectations" (reference): `:waiting`.
- `docs/extending.adoc` (how-to): "Write a hosted function that waits"
  (Zig in `host/zig/src/`, `glue/SwiftGlue.roc` exclusion, `zl.h`,
  `Build.park_check`). `docs/captures.adoc` (reference): the new columns and
  what `growth` compares. `docs/conventions.adoc` (reference): the
  `models/worker_pool.qnt` entry.
- `docs/wire-numbers.adoc` (reference): `roc_wait_` prefix and answer byte
  `254` (`WrongContext`).
- `AGENTS.md`: update "Roc runs on the main thread, or on its own worker
  thread" to "Roc runs on the main thread, or in a worker instance that is
  in one place at a time" (naming Zig coroutines, `zl_current()`, and the
  bytes/`FileEntry` crossing rule).
- Release notes: "A worker task can wait with `System.sleep!`; a waiting
  job holds no worker and no thread. Worker instances run on coroutines."

## Examples

Checksum (`examples/checksum/`): its Check Signature job waits on
`codesign` and `spctl` while the window stays live, which arrives with
"Run other programs from a worker task with `Cmd`". This issue ships with
the fixture alone.

## Decisions

- **Keep `limit` at `max(1, min(8, cores - 1))` for runnable jobs**: Do
  not raise `limit` because waits left the slots. Once preemption lands,
  captures of an app that computes and waits at once are the evidence for any
  change.
- **No shared waiter memory budget**: Bound each job individually via
  `memory_limit` (`workers/13`) rather than reserving half a worker memory
  budget for waiters as Windows does; 10,000 parked waiters held 343 MiB
  in the spike.

## Performance

- **What can grow:** Waiting jobs (up to 10,000), wakes a second and queued jobs. Threads, the CPU a waiter uses and the pool's work for each transition must not grow with them.
- **Record:** The specs of `tests/apps/worker-waits`, and the scenario `waits` in `bench/app` with 16, 64 and 256 jobs waiting. The host test holds the counts at 10,000.
- **Expected cost:** A waiting job holds no executor and uses no CPU. Threads are the executors, the timer and the host's own few, the same number at every size. While every job waits, the process wakes only when a wait ends. Memory for each waiter is the same at all three sizes. One park and one wake for each wait, and the page's turns and commands for each job are as before. `:waiting` is a spec bound.
- **Look for:** A timer or poll for each waiter. A scan over all instances to find a job or a free one. Stacks and heaps kept after a burst has ended. Idle wakeups that go on while nothing is due.
- **Queries:** `growth`, `workers`, `resources` (footprint, `threads_os`, `idle_wakeups` and `workers_running`), `effects` (queue, run, delivery) and `transitions` (`park`, `wake`, `resume`).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `System.sleep!` and `WaitHost.sleep!` (`roc_wait_sleep`, `host/zig/src/wait.zig`) wait via `zl_sleep` / `zl_event_wait`, clamp durations `> 4_294_967_295` without `u64` overflow, yield cleanly on `0`, and answer `WrongContext` (`254`) on the page and inside `prepare!`.
- [ ] `glue/SwiftGlue.roc` excludes Zig-implemented hosted modules from `RocHostedFunctions` (regenerating `host/roc_swift_abi.h`, `host/RocGlueCore.swift`, and `host/RocGlueWorkers.swift`); `host/zig/include/zl.h` declares `zl_sleep`, `zl_event_wait`, `zl_event_set`, `zl_event_new`, `zl_event_free`, and `zl_cancel`; `host/zig/src/wait.zig` implements `zl_event_free` as thread-safe and non-parking; `Build.park_check` enforces `_zl_sleep`/`_zl_event_wait` in `Build.parking` and `WorkerThread.o` in `Build.beneath_roc`.
- [ ] `WorkerThread` runs on `zio` coroutines with 64 MiB committed-whole stacks, `WorkerContext.current` reads `zl_current()`, stack reservation failures report `Lost(ResourceLimit)` cleanly, and 10,000 concurrent `sleep!` jobs complete on fewer than 40 threads without losing jobs.
- [ ] `models/worker_pool.qnt` (with `park`, `wake`, `resume`, `restore`/`matches`, all 8 new invariants and 8 witnesses) passes `quint test` and `quint run --mbt`, `host/tests/WorkerPoolModelTests.swift` passes in plain/ASan/TSan builds, and `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/worker-waits/`.
- [ ] `samples` has `threads_os` and `idle_wakeups`, `growth` compares threads and worker allocations, and the `waits` scenario of `bench/app` passes: starting the jobs is `linear`, and an action while they wait is `constant`, threads included.
- [ ] `docs/` and `AGENTS.md` updates, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- The spike: `plans/spike/worker-coroutines.md`,
  stages A to C and "Trace validation".
- roc-native-windows `docs/architecture.adoc`, "Effects that wait" (lines
  176-217); `platform/WaitHost.roc`; `host/src/effects/preempt.rs`
  (`wait_park`, line 2740);
  `host/crates/host-scheduler/src/scheduler.rs` (`DEFAULT_WAITING_CAP`,
  `READY_BURST`).
- SE-0296, "Async/await", "Proposed solution":
  https://github.com/swiftlang/swift-evolution/blob/main/proposals/0296-async-await.md
- The task allocator, `swift_task_alloc`:
  https://github.com/swiftlang/swift/blob/main/stdlib/public/Concurrency/TaskAlloc.cpp
- zio: https://github.com/lukewilliamboswell/zio (`main`, pinned at `c1c5371a019260a585064ac2c143aaeb080caef4`)
- The Swift prototype behind the `async` section: `proto/main.swift`,
  `proto/refused.swift` and `proto/roc_standin.h` beside this draft.
