---
title: Let a worker job wait without holding a pool slot
area: workers
kind: feature
size: L
depends_on: ["Build the Zig worker runtime on zio into libhost.a", "Model the worker pool's placement, cancel and timeout in Quint", "Write the host's standing rules and layout into the architecture chapter", "Validate logs of real host runs against the Quint models", "Check pure Roc with roc-star correctness and performance suites", "Split Workers.swift so a hosted effect family is one file"]
needs_roc_signals_release: no
touches: [platform/System.roc, platform/WaitHost.roc, platform/main.roc, platform/Engine.roc, glue/SwiftGlue.roc, scripts/src/Build.roc, host/roc_swift_abi.h, host/RocGlueCore.swift, host/RocGlueWorkers.swift, host/bridging.h, host/zig/include/zl.h, host/zig/src/wait.zig, host/workers/ZlEvent.swift (new), host/workers/WorkerThread.swift, host/workers/WorkerContext.swift, host/workers/WorkPool.swift, host/abi/Runtime.swift, host/interfaces.json, models/worker_pool.qnt, host/tests/WorkerPoolModelTests.swift, tests/star/host/WaitHost.roc, bench/workers/, tests/apps/workers/, examples/checksum/, cli/Spec.roc, scripts/src/Spec.roc, docs/architecture.adoc, docs/services.adoc, docs/architecture-services.adoc, docs/specs.adoc, docs/extending.adoc, docs/checking.adoc, docs/conventions.adoc, docs/wire-numbers.adoc, AGENTS.md]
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
answered. Note that delivering 10,000 simultaneous answers on the page
side can stall the main thread (7.4 s in the spike) until "Deliver
worker answers in batches" lands.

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
`WaitHost.sleep! : U64 => List(U8)`, bound as `roc_wait_sleep` (the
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

What follows from that, each measured in the spike:

- The instance's heap, handle table (`host/core/HandleTable.swift`) and
  jump buffer are already the instance's own. Only the thread key in
  `host/workers/WorkerContext.swift` goes. The runtime knows which
  coroutine each executor is running, and `WorkerContext.current` reads
  `zl_current()` via `host/bridging.h`. Nothing in Swift sets or clears a
  key around a park. With 10,000 instances on 7 executors no allocation
  reached another instance's heap, and the lookup cost 1.3 to 2.0 ns
  against 24.6 ns for an allocation and its free.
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

To prevent use-after-free races when a resource closes while a Dispatch
source or framework callback is in flight on another queue calling
`zl_event_set`, Swift defines one shared ARC-managed wrapper in
`host/workers/ZlEvent.swift`:

```swift
// Safe across threads: `raw` is immutable and `zl_event_set`/`zl_event_free`
// are thread-safe, non-parking Zig runtime entry points.
final class ZlEvent: @unchecked Sendable {
    let raw: OpaquePointer
    init() { raw = zl_event_new() }
    deinit { zl_event_free(raw) }
}
```

Every waiting hosted effect family (`Cmd`, `Pty`, `Tcp`, `HostedStreams`)
retains a `ZlEvent` both in its resource and in every in-flight callback
closure, never calling `zl_event_free` manually in `close()`. Because
ARC's final release can run on any callback queue or `@MainActor`,
`zl_event_free` in `host/zig/src/wait.zig` is explicitly required to be
thread-safe and non-parking.

Every wait in the host is one of the two. Whatever knows that the thing a
job waits for is ready sets the job's event: a Network.framework
completion handler, a Dispatch source on a descriptor or a child process,
the main thread for a stream. The runtime's own event loop is asked to
watch no descriptor, so no descriptor has to be closed through it, which
in the spike parked the closing job for up to 2.9 ms.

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

`limit` is the number of executors, with today's value and today's
switches in `Settings.current` (`host/core/Settings.swift`):
`max(1, min(8, cores - 1))`, `ROC_WORKERS` (`1...64`) and a spec's
`(worker-pool N)`. It no longer bounds instances.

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
waiting. In the spike's real host a job with a 300 ms timeout parked in a
5 s wait answered `Timeout`, and leaving a screen stopped 3,000 parked
jobs within a second. Standalone, 10,000 parked jobs that each held four
handles and a list of a thousand strings were stopped and freed in 132 ms.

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
sent while a job waited 300 ms inside a hosted function ran at 317 ms, and
at 55 ms when the wait was an `async` method with no Roc frames beneath
it. A job cannot block on Swift's shared pool either, which has one thread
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
one atomic add and a store into memory reserved up front, as in the
spike's trace, which added nothing measurable to parking 10,000 jobs
(48.5 ms with and without). Every kind of wait records its wake. The
spike's trace recorded wakes for events only, so its "no lost wake" was
never checked for a sleep or a socket. The model takes its bounds as
constants (`JOBS`, `EXECUTORS`, `LIMIT`, `WAITING_CAP`) and defines
`restore` and `matches`.

Captures come from the `nap` specs of `tests/apps/workers`, Checksum's
Check Signature spec once `Cmd` lands, and the waiting bench at 200 jobs.
The spike's findings bound them. A capture holds at most 200 jobs, because
checking keeps about 5 KB for each job at each step and 2,400 steps of 200
jobs took 2.5 GB. A log is cut into chunks of 100 to 2,000 steps at seam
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

`tests/apps/workers` gains a `nap` task that sleeps and answers. Specs,
each with `(worker-pool 1)`:

- four naps of 300 ms and one compute job: the compute job answers while
  `(expect-workers :waiting 4)` still holds, then all five answer;
- a nap cancelled while it sleeps: `:stopped 1`, and the next job runs;
- a nap with `timeout: Ms(50)` answers `Timeout`;
- `sleep!` called from a preparation answers `WrongContext`.

`expect-workers` gains `:waiting`. A sleep takes real time in a spec, as on
Windows, so the specs keep them short. Every example's specs run on
coroutines in the gate from this issue on; the spike ran only the six of
`examples/workers`.

Host tests: 10,000 naps wait on fewer than 32 threads and all answer; an
instance whose stack cannot be reserved answers `Lost` with
`resource_limit`; a wake set before its park ends the wait.

The standing performance suite. The spike's benches move to
`bench/workers/`: a small Roc platform, Roc job bodies and a Zig host over
the same runtime, with no AppKit, run by `bench/workers/run.sh` as
`bench/grid` and `bench/rows` are by theirs. Its Roc is built with
`--opt=speed --specialize=no`, the level an app ships at. This issue
brings `crawl` (waiting at scale), `wake` (delay from an event
to the job running), `park` (the cost of a switch), `startend`, `stack`
and `mixed`; later issues add theirs. Its one-thread-a-job baseline is not
carried over.

- In the gate: `run.sh --smoke`, a stage of `blueprint run check`, each
  scenario once and small, checking counts
  that do not depend on the machine: every job answered, none refused,
  `live_resources=0`, `leaked_allocs=0`, `fds_left=0`, and for `crawl` at
  10,000 fewer than 32 threads and under 64 KiB a waiter.
- Reported and not gated: every time and rate (the herd's wake, cancel-all,
  switches a second, job starts a second, memory after a burst), written
  as a table to `build/bench/workers/` and printed by the nightly
  workflow (`.github/workflows/nightly.yml`), which fails on none of
  them.

What is still unknown, and the run that settles it:

- Whether RSS memory returns after a burst: `zio`'s `stack_pool.zig` held
  250 MiB after 10,000 jobs ended in bench 7. `stop`'s `footprint_delta_mib`
  measured 10 s after the burst settles it, and any decay/trim fix belongs
  on `main` of `lukewilliamboswell/zio`.
- Intel (`x86_64-macos`): the runtime cross-compiles and passes `--reproduce`,
  and the Intel CI job's `bench/workers/run.sh --smoke` settles live
  execution on x86_64.
- What a debugger and a crash report show: parked coroutines are not OS
  threads, so `bt all` and crash reports show only currently executing
  jobs; `docs/checking.adoc` records the observed output.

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
  `Build.park_check`). `docs/checking.adoc` (how-to): "Run the worker
  benches". `docs/conventions.adoc` (reference): update `models/worker_pool.qnt`
  entry and `bench/workers` gate smoke run.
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
the fixture alone, the `nap` task of `tests/apps/workers/`.

## Decisions

- **Keep `limit` at `max(1, min(8, cores - 1))` for runnable jobs**: Do
  not raise `limit` automatically when moving waits off slots; use
  `bench/workers`'s `mixed` benchmark once preemption lands as the evidence
  for any change.
- **No shared waiter memory budget**: Bound each job individually via
  `memory_limit` (`workers/13`) rather than reserving half a worker memory
  budget for waiters as Windows does; 10,000 parked waiters held 343 MiB
  in the spike.
- **Define one shared ARC-managed `ZlEvent` with thread-safe, non-parking `zl_event_free`**:
  Place `final class ZlEvent: @unchecked Sendable` once in
  `host/workers/ZlEvent.swift` and require `zl_event_free` in
  `host/zig/src/wait.zig` to be thread-safe and non-parking so every
  waiting effect family (`Cmd`, `Pty`, `Tcp`, `HostedStreams`) can retain
  it across both resources and in-flight callback closures without
  `close()`/`zl_event_set` use-after-free races.

## Performance

- **What can grow:** Waiting jobs (up to 10,000), wakes a second and queued jobs. Threads, the CPU a waiter uses and the pool's work for each transition must not grow with them.
- **Record:** The `nap` specs of `tests/apps/workers`, and a scenario in `bench/app` with jobs waiting at 100, 1,000 and 10,000.
- **Expected cost:** A waiting job holds no executor and uses no CPU. Threads stay bounded by the executors, fewer than 32 at 10,000 waiters. Memory for each waiter is the same at all three sizes. One park and one wake for each wait, and the page's turns and commands for each job are as before. `:waiting` is a spec bound.
- **Look for:** A timer or poll for each waiter. A scan over all instances to find a job or a free one. Stacks and heaps kept after a burst has ended. The capture counts neither operating system threads nor wakeups (`threads_live` counts only threads the recorder knows), so add both counts.
- **Queries:** `workers`, `resources` (footprint and `workers_running`), `effects` (queue, run, delivery) and `transitions` (`park`, `wake`, `resume`).

The method is in [Show that it is efficient](../../docs/conventions.adoc#show-that-it-is-efficient).

## Acceptance Criteria

- [ ] `System.sleep!` and `WaitHost.sleep!` (`roc_wait_sleep`, `host/zig/src/wait.zig`) wait via `zl_sleep` / `zl_event_wait`, clamp durations `> 4_294_967_295` without `u64` overflow, yield cleanly on `0`, and answer `WrongContext` (`254`) on the page and inside `prepare!`.
- [ ] `glue/SwiftGlue.roc` excludes Zig-implemented hosted modules from `RocHostedFunctions` (regenerating `host/roc_swift_abi.h`, `host/RocGlueCore.swift`, and `host/RocGlueWorkers.swift`); `host/zig/include/zl.h` declares `zl_sleep`, `zl_event_wait`, `zl_event_set`, `zl_event_new`, `zl_event_free`, and `zl_cancel`; `host/workers/ZlEvent.swift` defines the shared ARC-managed `final class ZlEvent: @unchecked Sendable` and `host/zig/src/wait.zig` implements `zl_event_free` as thread-safe and non-parking; `Build.park_check` enforces `_zl_sleep`/`_zl_event_wait` in `Build.parking` and `WorkerThread.o` in `Build.beneath_roc`.
- [ ] `WorkerThread` runs on `zio` coroutines with 64 MiB committed-whole stacks, `WorkerContext.current` reads `zl_current()`, stack reservation failures report `Lost(ResourceLimit)` cleanly, and 10,000 concurrent `sleep!` jobs complete on `< 32` threads without losing jobs.
- [ ] `models/worker_pool.qnt` (with `park`, `wake`, `resume`, `restore`/`matches`, all 8 new invariants and 8 witnesses) passes `quint test` and `quint run --mbt`, `host/tests/WorkerPoolModelTests.swift` passes in plain/ASan/TSan builds, and `Trace.roc` validates `ROC_HOST_OBSERVE=lossless` captures from `tests/apps/workers/` (`nap` specs with `(expect-workers :waiting ...)`) and the 200-job waiting bench.
- [ ] `bench/workers/run.sh --smoke` (`crawl`, `wake`, `park`, `startend`, `stack`, `mixed`), 10-second post-burst `footprint_delta_mib` tracking, Intel CI smoke, `docs/` + `AGENTS.md` updates, `blueprint run check`, and `blueprint run docs` pass.
- [ ] Its captures show that it is efficient, as "Performance" asks: the pull request names the largest costs that remain with their reasons, and the best improvement left out.

## References

- The spike: `plans/spike/worker-coroutines.md`,
  stages A to C, benches 1, 2, 4, 7, 8, 9 and 12, and "Trace validation".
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
- The Swift prototype behind the `async` numbers: `proto/main.swift`,
  `proto/refused.swift` and `proto/roc_standin.h` beside this draft.
